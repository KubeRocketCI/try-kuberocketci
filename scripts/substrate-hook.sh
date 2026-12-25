#!/usr/bin/env bash
# Optional, after `make e2e` and `make substrate-integrate`: per-project setup of Codebase test-go-app
# for krci-agent-dispatcher: the project hook and the protected branch agent/*. Every value comes from
# the cluster:
#   * project: Codebase krci/test-go-app (.spec.gitUrlPath);
#   * GitLab: GitServer krci/gitlab (.spec.gitHost, .spec.httpsPort), Maintainer token in its secret
#     (.spec.secretRef.name or .spec.nameSshKeySecret, the CRD accepts one of them; key token), CA in
#     configmap krci/gitlab-ca;
#   * hook URL: https://<host of Ingress krci-agents/krci-agent-dispatcher>/hook; token: key
#     hook-token of the dispatcher credentials, secret krci-agents/krci-agent-dispatcher.
# The hook with that exact URL is created or updated: issue and note events only, SSL verification on.
# Other hooks are not changed. A test delivery must reach the dispatcher (/hook 202 in its log).
# Protected branch agent/*: push Developers (30), merge Maintainers (40), force push off. Created when
# missing; deleted and re-created when any value differs (including user/group entries). The default
# branch protection is not touched.
# Tokens go to curl from a process substitution, never in argv or output.
set -euo pipefail

CTX="${CTX:-kind-krci}"
NS="${NS:-krci}"
CODEBASE=test-go-app
AGENTS_NS=krci-agents
DISPATCHER=krci-agent-dispatcher
AGENT_BRANCHES='agent/*'
KUBECTL="kubectl --context $CTX"
TMP="$(umask 077; mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

fail() { echo "FAIL $*" >&2; exit 1; }
jget() { $KUBECTL "$@" 2>/dev/null || true; }
# secret_token <namespace> <secret> <key>: the decoded value of the key.
secret_token() { jget -n "$1" get secret "$2" -o jsonpath="{.data.$3}" | base64 -d; }

# api METHOD PATH [curl args]: GitLab REST call; prints the body, then the HTTP code on the last line.
api() {
  local method="$1" path="$2"
  shift 2
  curl -sS --noproxy '*' --resolve "$GL_HOST:$GL_PORT:127.0.0.1" --cacert "$TMP/gitlab-ca.crt" \
    -X "$method" -H @<(printf 'PRIVATE-TOKEN: %s\n' "$GL_TOKEN") -H 'Content-Type: application/json' \
    -w '\n%{http_code}' "$@" "https://$GL_HOST:$GL_PORT/api/v4/$path"
}

# call METHOD PATH [curl args]: api with a 2xx check; prints the body.
call() {
  local out code
  out="$(api "$@")" || fail "GitLab $1 $2: curl error"
  code="$(tail -n 1 <<<"$out")"
  case "$code" in 2??) sed '$d' <<<"$out" ;; *) fail "GitLab $1 $2: HTTP $code" ;; esac
}

echo "==> Preconditions"
[ "$(jget -n "$NS" get codebase "$CODEBASE" -o jsonpath='{.status.available}')" = true ] \
  || fail "Codebase $NS/$CODEBASE not available: run make e2e first"
PROJECT="$(jget -n "$NS" get codebase "$CODEBASE" -o jsonpath='{.spec.gitUrlPath}')"
PROJECT="${PROJECT#/}"
GIT_SERVER="$(jget -n "$NS" get codebase "$CODEBASE" -o jsonpath='{.spec.gitServer}')"
GL_HOST="$(jget -n "$NS" get gitserver "$GIT_SERVER" -o jsonpath='{.spec.gitHost}')"
GL_PORT="$(jget -n "$NS" get gitserver "$GIT_SERVER" -o jsonpath='{.spec.httpsPort}')"
GL_SECRET="$(jget -n "$NS" get gitserver "$GIT_SERVER" -o jsonpath='{.spec.secretRef.name}{.spec.nameSshKeySecret}')"
[ -n "$PROJECT" ] && [ -n "$GL_HOST" ] && [ -n "$GL_SECRET" ] || fail "GitServer $NS/$GIT_SERVER incomplete: run make e2e first"
GL_PORT="${GL_PORT:-443}"
jget -n "$NS" get configmap gitlab-ca -o jsonpath='{.data.gitlab-ca\.crt}' >"$TMP/gitlab-ca.crt"
grep -q 'BEGIN CERTIFICATE' "$TMP/gitlab-ca.crt" || fail "no CA (key gitlab-ca.crt) in configmap $NS/gitlab-ca"
HOOK_HOST="$(jget -n "$AGENTS_NS" get ingress "$DISPATCHER" -o jsonpath='{.spec.rules[0].host}')"
[ -n "$HOOK_HOST" ] || fail "Ingress $AGENTS_NS/$DISPATCHER not found: run make substrate-integrate first"
HOOK_URL="https://$HOOK_HOST/hook"
HOOK_TOKEN="$(secret_token "$AGENTS_NS" "$DISPATCHER" hook-token)"
[ -n "$HOOK_TOKEN" ] || fail "no hook-token in secret $AGENTS_NS/$DISPATCHER: run make substrate-integrate first"
GL_TOKEN="$(secret_token "$NS" "$GL_SECRET" token)"
[ -n "$GL_TOKEN" ] || fail "no token in secret $NS/$GL_SECRET"
TEKTON_HOOK="$(jget -n "$NS" get codebase "$CODEBASE" -o jsonpath='{.status.webHookRef}')"
echo "    project $PROJECT on $GL_HOST; hook URL $HOOK_URL"

echo "==> Hook $HOOK_URL on $PROJECT"
PID="$(call GET "projects/$(jq -rn --arg p "$PROJECT" '$p | @uri')" | jq -r '.id')"
HID="$(call GET "projects/$PID/hooks?per_page=100" | jq -r --arg u "$HOOK_URL" 'first(.[] | select(.url == $u) | .id) // empty')"
[ -z "$HID" ] || [ "$HID" != "$TEKTON_HOOK" ] || fail "hook $HID is the Tekton hook of Codebase $CODEBASE"
jq -n --arg u "$HOOK_URL" --rawfile t <(printf '%s' "$HOOK_TOKEN") '{
  url: $u, token: $t, enable_ssl_verification: true,
  issues_events: true, note_events: true,
  push_events: false, merge_requests_events: false, tag_push_events: false, pipeline_events: false,
  job_events: false, wiki_page_events: false, confidential_issues_events: false,
  confidential_note_events: false, deployment_events: false, releases_events: false,
  feature_flag_events: false, emoji_events: false, resource_access_token_events: false}' >"$TMP/hook.json"
if [ -n "$HID" ]; then
  call PUT "projects/$PID/hooks/$HID" --data-binary @"$TMP/hook.json" >/dev/null
  echo "    hook $HID updated"
else
  HID="$(call POST "projects/$PID/hooks" --data-binary @"$TMP/hook.json" | jq -r '.id')"
  echo "    hook $HID created"
fi

echo "==> Protected branch $AGENT_BRANCHES on $PROJECT"
PB_URI="$(jq -rn --arg b "$AGENT_BRANCHES" '$b | @uri')"
PB="$(call GET "projects/$PID/protected_branches?per_page=100" | jq -c --arg n "$AGENT_BRANCHES" 'first(.[] | select(.name == $n)) // empty')"
PB_OK='[.push_access_levels[] | [.access_level, .user_id, .group_id]] == [[30, null, null]]
  and [.merge_access_levels[] | [.access_level, .user_id, .group_id]] == [[40, null, null]]
  and .allow_force_push == false'
if [ -n "$PB" ] && jq -e "$PB_OK" <<<"$PB" >/dev/null; then
  echo "    $AGENT_BRANCHES present: push Developers, merge Maintainers, force push off"
else
  [ -z "$PB" ] || call DELETE "projects/$PID/protected_branches/$PB_URI" >/dev/null
  jq -n --arg n "$AGENT_BRANCHES" '{name: $n, push_access_level: 30, merge_access_level: 40, allow_force_push: false}' >"$TMP/protected.json"
  call POST "projects/$PID/protected_branches" --data-binary @"$TMP/protected.json" >/dev/null
  echo "    $AGENT_BRANCHES $([ -n "$PB" ] && echo fixed || echo created): push Developers, merge Maintainers, force push off"
fi

echo "==> Test delivery"
SINCE="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
CODE="$(api POST "projects/$PID/hooks/$HID/test/push_events" | tail -n 1)"
case "$CODE" in 2??) ;; *) fail "test delivery: GitLab HTTP $CODE" ;; esac
for _ in 1 2 3 4 5 6; do
  if jget -n "$AGENTS_NS" logs "deploy/$DISPATCHER" --since-time="$SINCE" \
    | jq -e -R 'fromjson? | select(.httpRequest.path == "/hook" and .httpResponse.status == 202)' >/dev/null; then
    echo "    hook $HID ready: GitLab $CODE, dispatcher /hook 202"
    exit 0
  fi
  sleep 2
done
fail "test delivery: GitLab $CODE, but no /hook 202 in the $DISPATCHER log"

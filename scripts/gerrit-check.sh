#!/usr/bin/env bash
# Checks that Gerrit has no SSH, then DNS, CA trust and the CI credential, after
# `make gerrit-up`. Writes nothing to Gerrit.
set -euo pipefail

CTX="${CTX:-kind-krci}"
NS="krci"
ARGOCD_NS="${ARGOCD_NS:-argocd}"
HOST="gerrit-krci.127.0.0.1.nip.io"
ARGOCD_HOST="argocd.127.0.0.1.nip.io"
REPO="https://${HOST}/All-Projects"
KUBECTL="kubectl --context $CTX"

echo "==> No SSH: Service ports, Secrets, sshd.listenAddress"
PORTS="$($KUBECTL -n "$NS" get svc gerrit -o jsonpath='{.spec.ports[*].name}')"
[ "$PORTS" = ui ] || { echo "!! Service gerrit: want the port ui only, got: $PORTS" >&2; exit 1; }
SECRETS="$($KUBECTL -n "$NS" get secret -o name)"
if KEYS="$(grep -E '^secret/(gerrit-admin|.*-sshkey)$' <<<"$SECRETS")"; then
  echo "!! SSH key Secrets in ns $NS:" $KEYS >&2
  exit 1
fi
LISTEN="$($KUBECTL -n "$NS" exec deploy/gerrit -- \
  git config -f /var/gerrit/review_site/etc/gerrit.config --get-all sshd.listenAddress)" || LISTEN=""
[ "$LISTEN" = off ] || { echo "!! sshd.listenAddress of Gerrit: want off, got: ${LISTEN:-nothing}" >&2; exit 1; }
echo "    none"

echo "==> codebase-operator pod: resolve $HOST, git ls-remote"
$KUBECTL -n "$NS" exec deploy/codebase-operator -- getent hosts "$HOST"
# The credential goes through stdin, not through an argument.
$KUBECTL -n "$NS" get secret ci-gerrit -o json | python3 -I -c '
import base64, json, sys
d = {k: base64.b64decode(v) for k, v in json.load(sys.stdin)["data"].items()}
print("Authorization: Basic " + base64.b64encode(d["username"] + b":" + d["token"]).decode())' |
  $KUBECTL -n "$NS" exec -i deploy/codebase-operator -- sh -c '
    IFS= read -r header
    # The roots of SSL_CERT_DIR in one file, as the operator gives them to git.
    bundle="$(mktemp)"; IFS=:
    for dir in $SSL_CERT_DIR; do cat "$dir"/* >>"$bundle" 2>/dev/null || true; done
    GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=http.extraHeader GIT_CONFIG_VALUE_0="$header" \
    GIT_SSL_CAINFO="$bundle" GIT_TERMINAL_PROMPT=0 git ls-remote "$1"
    status=$?; rm -f "$bundle"; exit $status' sh "$REPO"

echo "==> TaskRun of git-clone with secret ci-gerrit"
TR="$($KUBECTL -n "$NS" create -o name -f - <<EOF
apiVersion: tekton.dev/v1
kind: TaskRun
metadata:
  generateName: gerrit-check-
spec:
  taskRef:
    name: git-clone
  params:
    - name: url
      value: ${REPO}
    - name: revision
      value: refs/meta/config
    - name: verbose
      value: "false"
  workspaces:
    - name: output
      emptyDir: {}
    - name: ssh-directory
      secret:
        secretName: ci-gerrit
EOF
)"
STATE=""
for _ in $(seq 1 60); do
  STATE="$($KUBECTL -n "$NS" get "$TR" -o jsonpath='{.status.conditions[?(@.type=="Succeeded")].status}')"
  case "$STATE" in True | False) break ;; esac
  sleep 5
done
$KUBECTL -n "$NS" logs "$($KUBECTL -n "$NS" get "$TR" -o jsonpath='{.status.podName}')" --all-containers --tail=20 || true
$KUBECTL -n "$NS" delete "$TR" --wait=false
[ "$STATE" = True ] || { echo "!! $TR did not succeed (status: ${STATE:-none})" >&2; exit 1; }

echo "==> Argo CD repository connection $REPO"
argocd_api() { curl -sS -m 60 --noproxy "$ARGOCD_HOST" --resolve "$ARGOCD_HOST:80:127.0.0.1" -H 'Content-Type: application/json' "$@"; }
SESSION="$($KUBECTL -n "$ARGOCD_NS" get secret argocd-initial-admin-secret -o json | python3 -I -c '
import base64, json, sys
pw = base64.b64decode(json.load(sys.stdin)["data"]["password"]).decode()
print(json.dumps({"username": "admin", "password": pw}))' |
  argocd_api -d @- "http://$ARGOCD_HOST/api/v1/session" |
  python3 -I -c 'import json,sys; print(json.load(sys.stdin)["token"])')"
# A temporary repository entry with no credential: Argo CD takes it from the repo-creds.
trap '$KUBECTL -n "$ARGOCD_NS" delete secret gerrit-check-repo --ignore-not-found' EXIT
$KUBECTL apply -f - <<EOF
apiVersion: v1
kind: Secret
metadata:
  name: gerrit-check-repo
  namespace: ${ARGOCD_NS}
  labels:
    argocd.argoproj.io/secret-type: repository
stringData:
  type: git
  url: ${REPO}
EOF
STATE=""
for _ in $(seq 1 36); do
  STATE="$(argocd_api -K <(printf 'header = "Authorization: Bearer %s"\n' "$SESSION") \
    "http://$ARGOCD_HOST/api/v1/repositories?forceRefresh=true" | REPO="$REPO" python3 -I -c '
import json, os, sys
for item in json.load(sys.stdin).get("items") or []:
    if item["repo"] == os.environ["REPO"]:
        state = item.get("connectionState") or {}
        print(state.get("status", ""), state.get("message", ""))')" || STATE=""
  case "$STATE" in Successful*) break ;; esac
  sleep 5
done
echo "    connectionState: ${STATE:-repository not listed}"
case "$STATE" in Successful*) ;; *) echo "!! Argo CD cannot connect to $REPO" >&2; exit 1 ;; esac

echo ""
echo "==> gerrit-check passed"

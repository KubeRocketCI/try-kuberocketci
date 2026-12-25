#!/usr/bin/env bash
# Post-KRCI GitLab integration. Requires `make krci` done first (codebase-operator, the
# edp-tekton tasks, the chart-rendered GitServer/EventListener). Pairs with
# scripts/gitlab-up.sh. Adds what the Helm chart cannot express:
#   1. mount the GitLab CA into codebase-operator (the chart has no hook for its
#      volumes; gitfusion gets the same CA declaratively via gitfusion.volumes in values),
#   2. patch the upstream gitlab-set-status task (self-signed TLS; host parse on
#      edp-tekton < 0.31.0),
#   3. onboard the krci-gitops Codebase (the chart has no `codebases` values section),
#   4. wire the GitLab Package Registry into the maven/python/npm/pnpm builds (settings
#      ConfigMaps + task patches; the Tasks are chart-owned, Helm SSA resets them, so
#      they are re-applied here). See docs/registry-integration.md.
# The GitServer/EventListener/Ingress come from edp-tekton.gitServers.
set -euo pipefail

CTX="${CTX:-kind-krci}"
NS="${NS:-krci}"
GS_NAME="gitlab"
WILDCARD="${WILDCARD:-127.0.0.1.nip.io}"
GL_HOST="gitlab.${WILDCARD}"
KUBECTL="kubectl --context $CTX"
HERE="$(cd "$(dirname "$0")/.." && pwd)"

# The snapshot codebase-operator enforces SSH host key verification against its
# ssh-known-hosts ConfigMap (chart: knownHosts.*; not disableable). GitLab generates
# host keys per install, so they are pinned here from the running GitLab. The CM is
# chart-owned (helm upgrade resets it; this step re-applies); the operator picks up CM
# edits without a restart. No-op in release mode (no such ConfigMap).
KH_CM="codebase-operator-ssh-known-hosts"
if $KUBECTL -n "$NS" get cm "$KH_CM" >/dev/null 2>&1; then
  echo "==> Pinning the GitLab SSH host keys ($GL_HOST, ports 22+32222) in cm $KH_CM"
  # Both address forms: the GitServer connect check dials :32222 (bracket form); git
  # clone/push dials :22 (bare hostname). Same gitlab svc.
  KNOWN="$($KUBECTL -n gitlab exec deploy/gitlab -- sh -c 'cat /etc/gitlab/ssh_host_*.pub' \
    | awk -v h="$GL_HOST" 'NF>=2 {print "["h"]:32222 "$1" "$2; print h" "$1" "$2}')"
  CUR="$($KUBECTL -n "$NS" get cm "$KH_CM" -o jsonpath='{.data.ssh_known_hosts}')"
  PATCH="$(CUR="$CUR" KNOWN="$KNOWN" HOST="$GL_HOST" python3 -c "
import json, os
cur, known, host = os.environ['CUR'], os.environ['KNOWN'], os.environ['HOST']
kept = [l for l in cur.splitlines()
        if not l.strip().startswith((host, '[' + host))]
merged = '\n'.join(kept).rstrip() + '\n' + known + '\n'
print(json.dumps({'data': {'ssh_known_hosts': merged}}) if merged != cur else '')")"
  if [ -n "$PATCH" ]; then
    $KUBECTL -n "$NS" patch cm "$KH_CM" -p "$PATCH"
  else
    echo "    already pinned"
  fi
fi

echo "==> Waiting for the chart-rendered GitServer ($GS_NAME) to connect"
for _ in $(seq 1 60); do
  conn="$($KUBECTL -n "$NS" get gitserver "$GS_NAME" -o jsonpath='{.status.connected}' 2>/dev/null || true)"
  [ "$conn" = "true" ] && break
  sleep 5
done
echo "    gitserver/$GS_NAME connected=${conn:-<none>}"

echo "==> Trusting the GitLab self-signed CA in codebase-operator (cm gitlab-ca from gitlab-up)"
# The operator's GitLab REST client verifies TLS (skipWebhookSSLVerification covers
# webhooks only); without the CA, project/webhook creation fails with x509 "unknown
# authority". The CA is mounted into /etc/ssl/certs (Go scans that dir in addition to
# the system bundle; public CAs keep working). Additive volume/mount: `make krci` keeps
# it (helm 3-way merge).
OP_CN="$($KUBECTL -n "$NS" get deploy codebase-operator -o jsonpath='{.spec.template.spec.containers[0].name}')"
$KUBECTL -n "$NS" patch deploy codebase-operator --type strategic -p "{\"spec\":{\"template\":{\"spec\":{\"volumes\":[{\"name\":\"gitlab-ca\",\"configMap\":{\"name\":\"gitlab-ca\"}}],\"containers\":[{\"name\":\"${OP_CN}\",\"volumeMounts\":[{\"name\":\"gitlab-ca\",\"mountPath\":\"/etc/ssl/certs/gitlab-ca.crt\",\"subPath\":\"gitlab-ca.crt\",\"readOnly\":true}]}]}}}}"
$KUBECTL -n "$NS" rollout status deploy/codebase-operator --timeout=120s

echo "==> Fixing the gitlab-set-status task (self-signed TLS)"
# A Task script with read_token (edp-tekton >= 0.31.0) takes the token from a file and
# parses every git URL form: it needs only the CA. An older script parses the
# ssh://…:32222/… URL to host "ssh" and verifies TLS against the self-signed cert:
# it is replaced with scripts/gitlab-set-status.py.
if $KUBECTL -n "$NS" get task gitlab-set-status >/dev/null 2>&1; then
  PATCH="$($KUBECTL -n "$NS" get task gitlab-set-status -o json \
    | SCRIPT_FILE="$HERE/scripts/gitlab-set-status.py" python3 -c '
import json, os, sys
spec = json.load(sys.stdin)["spec"]
step = spec["steps"][0]
ops = []
def put(path, current, wanted):
    if wanted != current:
        ops.append({"op": "add", "path": path, "value": wanted})
def with_entry(items, entry):
    return [i for i in items or [] if i["name"] != entry["name"]] + [entry]
if "def read_token" in step["script"]:
    put("/spec/volumes", spec.get("volumes"), with_entry(spec.get("volumes"),
        {"name": "gitlab-ca", "configMap": {"name": "gitlab-ca"}}))
    put("/spec/steps/0/volumeMounts", step.get("volumeMounts"), with_entry(step.get("volumeMounts"),
        {"name": "gitlab-ca", "mountPath": "/etc/gitlab-ca", "readOnly": True}))
    put("/spec/steps/0/env", step.get("env"), with_entry(step.get("env"),
        {"name": "SSL_CERT_FILE", "value": "/etc/gitlab-ca/gitlab-ca.crt"}))
else:
    with open(os.environ["SCRIPT_FILE"]) as f:
        put("/spec/steps/0/script", step["script"], f.read())
print(json.dumps(ops) if ops else "")')"
  if [ -n "$PATCH" ]; then
    $KUBECTL -n "$NS" patch task gitlab-set-status --type=json -p "$PATCH"
  else
    echo "    already patched"
  fi
else
  echo "    (skip) gitlab-set-status task not found — run 'make krci' first"
fi

echo "==> Wiring the GitLab Package Registry into the build tasks"
# One schema for every language: publish to the codebase's own GitLab project registry,
# resolve from the krci group registry (a virtual aggregate over every project in the
# group). Two layers per language:
#   settings ConfigMap  — what the ecosystem's own config language can express (URLs,
#                         credentials). Named gitlab-*-settings, referenced from
#                         values/edp-install.yaml (tekton.configs.*ConfigMap); not
#                         chart-rendered, so a plain apply suffices.
#   task patch          — what that config language cannot express (per-build
#                         CI_PROJECT_ID, TLS trust). Chart-owned: Helm SSA resets these
#                         on every `make krci`, hence --force-conflicts here.
# Requires secret ci-nexus + cm gitlab-ca (both from gitlab-up). docs/registry-integration.md.
for settings in maven npm python; do
  $KUBECTL apply -f "$HERE/manifests/gitlab-${settings}-settings.yaml" >/dev/null
done
echo "    settings: gitlab-{maven,npm,python}-settings applied (chart-independent)"

patch_task() {  # $1 = task name, $2 = one-line summary
  if ! $KUBECTL -n "$NS" get task "$1" >/dev/null 2>&1; then
    echo "    (skip) $1 task not found — run 'make krci' first"
    return 0
  fi
  $KUBECTL apply --server-side --force-conflicts -f "$HERE/manifests/$1-task-gitlab.yaml" >/dev/null
  echo "    $1: $2"
}

# edp-npm/edp-pnpm are the build tasks: resolve-only from the group registry (CA
# needed); pnpm also needs an explicit userconfig to read the .npmrc (the stock task
# sets none).
patch_task maven    "publish -> projects/<codebase>, resolve -> groups/$NS"
patch_task python   "publish -> projects/<codebase>, resolve -> groups/$NS"
patch_task npm      "publish -> projects/<codebase>, resolve -> groups/$NS"
patch_task edp-npm  "resolve -> groups/$NS (build task: CA)"
patch_task edp-pnpm "resolve -> groups/$NS (build task: userconfig + CA)"

echo "==> Onboarding the KubeRocketCI GitOps repository ($NS/krci-gitops)"
# The codebase-operator restarts after the CA patch; its Codebase validating webhook
# (vcodebase.kb.io) can lag the Deployment's Available condition by a few seconds, and
# a bare apply then fails with "context deadline exceeded". A server-side dry-run
# invokes the webhook; polled until it succeeds, then apply.
for _ in $(seq 1 30); do
  $KUBECTL apply --dry-run=server -f "$HERE/manifests/krci-gitops.yaml" >/dev/null 2>&1 && break
  echo "    codebase webhook not serving yet; waiting..."
  sleep 5
done
$KUBECTL apply -f "$HERE/manifests/krci-gitops.yaml"

echo ""
echo "==> gitlab-integrate done."
echo "    GitServer : $GS_NAME  -> kubectl -n $NS get gitservers"
echo "    Webhook   : EventListener edp-$GS_NAME (chart-managed), host el-$GS_NAME-$NS.<wildcard>"
echo "    GitOps    : $NS/krci-gitops    Registry: gitlab.<wildcard>:5050 -> /$NS/<codebase>"
echo "    Validate  : make e2e   (MR -> review -> merge -> build -> deploy demo/dev; PASS = all green)"

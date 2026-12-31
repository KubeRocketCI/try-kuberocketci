#!/usr/bin/env bash
# Post-KRCI Argo CD integration. Requires `make krci` and `make gitlab-up` done first:
# secret ci-gitlab, namespace krci, Argo CD running, GitLab reachable.
# Baseline install is `make argocd` (helm + krci AppProject). This script adds what the
# chart values cannot express:
#   1. GitLab repo credentials (repo-creds) in ns argocd, over HTTPS,
#   2. the GitLab certificate in argocd-tls-certs-cm,
#   3. a krci-ci API token stored as the `ci-argocd` integration secret (ns krci).
# Docs: https://docs.kuberocketci.io/docs/operator-guide/cd/argocd-integration
set -euo pipefail

CTX="${CTX:-kind-krci}"
NS="${NS:-krci}"
ARGOCD_NS="${ARGOCD_NS:-argocd}"
GL_NS="${GL_NS:-gitlab}"
WILDCARD="${WILDCARD:-127.0.0.1.nip.io}"
GL_HOST="gitlab.${WILDCARD}"
ARGOCD_HOST="argocd.${WILDCARD}"
KUBECTL="kubectl --context $CTX"

echo "==> Waiting for Argo CD server to be ready"
$KUBECTL -n "$ARGOCD_NS" rollout status deploy/argocd-server --timeout=300s

GL_CRT="$($KUBECTL -n "$GL_NS" get secret gitlab-tls --ignore-not-found -o jsonpath='{.data.tls\.crt}')"
if [ -z "$GL_CRT" ]; then echo "!! secret gitlab-tls not found in ns $GL_NS — run 'make gitlab-up' first" >&2; exit 1; fi

# 1) ---------------------------------------------------------------------------
echo "==> Registering GitLab repo credentials (repo-creds) in ns/$ARGOCD_NS"
# `make gitlab-users` revokes the token and updates this copy.
HTTPS_CREDS="$($KUBECTL -n "$NS" get secret ci-gitlab -o json | HOST="$GL_HOST" ARGOCD_NS="$ARGOCD_NS" python3 -I -c '
import base64, json, os, sys
data = json.load(sys.stdin).get("data") or {}
missing = [k for k in ("token", "username") if not data.get(k)]
if missing:
    sys.exit("!! ci-gitlab has no %s: run make gitlab-users first" % " and no ".join(missing))
b64 = lambda s: base64.b64encode(s.encode()).decode()
print(json.dumps({
  "apiVersion": "v1", "kind": "Secret",
  "metadata": {"name": "gitlab-creds-https", "namespace": os.environ["ARGOCD_NS"],
               "labels": {"argocd.argoproj.io/secret-type": "repo-creds"}},
  "data": {"type": b64("git"), "url": b64("https://%s/" % os.environ["HOST"]),
           "username": data["username"], "password": data["token"]}}))')"
# Server-side apply: no last-applied annotation with a copy of the token.
printf '%s' "$HTTPS_CREDS" |
  $KUBECTL apply --server-side --force-conflicts --field-manager=argocd-integrate -f -

# 2) ---------------------------------------------------------------------------
echo "==> Adding the GitLab certificate to Argo CD (argocd-tls-certs-cm)"
# The chart sets no key in this ConfigMap: a helm upgrade keeps the patched certificates.
CM_PATCH="$(printf '%s' "$GL_CRT" | HOST="$GL_HOST" python3 -I -c '
import base64, json, os, sys
print(json.dumps({"data": {os.environ["HOST"]: base64.b64decode(sys.stdin.read()).decode()}}))')"
$KUBECTL -n "$ARGOCD_NS" patch cm argocd-tls-certs-cm --type merge -p "$CM_PATCH"

# 3) ---------------------------------------------------------------------------
echo "==> Patching the deploy-applicationset-cli task for a plaintext Argo CD server"
# Argo CD serves plain HTTP (server.insecure=true). The stock task's argocd CLI defaults
# to TLS (ARGOCD_OPTS lacks --plaintext): https://argocd-server.argocd.svc:80 ->
# "connection reset". The patch adds --plaintext. `make krci` keeps it (helm 3-way merge
# leaves chart-unchanged fields).
if $KUBECTL -n "$NS" get task deploy-applicationset-cli >/dev/null 2>&1; then
  P="$($KUBECTL -n "$NS" get task deploy-applicationset-cli -o json | python3 -c "
import json,sys
d=json.load(sys.stdin)
for i,s in enumerate(d['spec']['steps']):
    if s['name']=='wait-for-deploy' and '--plaintext' not in s['script']:
        new=s['script'].replace('--core=false --grpc-web\"','--core=false --grpc-web --plaintext\"')
        print(json.dumps([{'op':'replace','path':f'/spec/steps/{i}/script','value':new}])); break
")"
  [ -n "$P" ] && $KUBECTL -n "$NS" patch task deploy-applicationset-cli --type=json -p "$P"
else
  echo "    (skip) task deploy-applicationset-cli not found — run 'make krci' first"
fi

echo "==> Creating the ci-argocd integration secret (ns/$NS)"
# Admin login over the ingress, then a non-expiring token for the krci-ci account
# (accounts.krci-ci: apiKey in values/argo-cd.yaml). KRCI's deploy task and the Portal
# read ci-argocd (label integration-secret) to reach the Argo CD API in-cluster.
ADMIN_PW="$($KUBECTL -n "$ARGOCD_NS" get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d)"
API="http://${ARGOCD_HOST}"
for _ in $(seq 1 30); do
  SESSION="$(curl -fsS -m 10 -X POST "$API/api/v1/session" \
    -H 'Content-Type: application/json' \
    -d "$(printf '{"username":"admin","password":"%s"}' "$ADMIN_PW")" 2>/dev/null \
    | grep -o '"token":"[^"]*"' | head -1 | sed -E 's/.*:"([^"]*)"/\1/')"
  [ -n "${SESSION:-}" ] && break
  echo "    Argo CD API not ready yet; waiting..."; sleep 5
done
[ -z "${SESSION:-}" ] && { echo "!! could not authenticate to Argo CD API at $API" >&2; exit 1; }

# A krci-ci token does not expire: the stored one stays while Argo CD accepts it.
CI_TOKEN="$($KUBECTL -n "$NS" get secret ci-argocd --ignore-not-found -o jsonpath='{.data.token}' | base64 -d)"
USERINFO="$(curl -fsS -m 10 "$API/api/v1/session/userinfo" -H "Authorization: Bearer $CI_TOKEN")"
if [[ "$USERINFO" != *'"username":"krci-ci"'* ]]; then
  CI_TOKEN="$(curl -fsS -m 10 -X POST "$API/api/v1/account/krci-ci/token" \
    -H "Authorization: Bearer $SESSION" -H 'Content-Type: application/json' -d '{}' \
    | grep -o '"token":"[^"]*"' | head -1 | sed -E 's/.*:"([^"]*)"/\1/')"
  [ -z "${CI_TOKEN:-}" ] && { echo "!! failed to mint krci-ci token (is accounts.krci-ci=apiKey set?)" >&2; exit 1; }
fi

cat <<EOF | $KUBECTL apply -f -
apiVersion: v1
kind: Secret
metadata:
  name: ci-argocd
  namespace: ${NS}
  labels:
    app.edp.epam.com/integration-secret: "true"
    app.edp.epam.com/secret-type: "argocd"
type: Opaque
stringData:
  token: "${CI_TOKEN}"
  url: "http://argocd-server.${ARGOCD_NS}.svc:80"
EOF

echo ""
echo "==> argocd-integrate done."
echo "    Repo creds : secret/gitlab-creds-https (ns $ARGOCD_NS), repo-creds for https://${GL_HOST}/"
echo "    TLS cert   : ${GL_HOST} added to argocd-tls-certs-cm"
echo "    Integration: secret/ci-argocd (ns $NS) -> http://argocd-server.${ARGOCD_NS}.svc:80"
echo "    UI         : http://${ARGOCD_HOST}  (admin; password via 'make status')"

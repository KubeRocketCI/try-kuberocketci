#!/usr/bin/env bash
# Gerrit over HTTPS in ns krci. Requires `make krci` and `make argocd`. Re-runnable.
# GERRIT_OPERATOR_CHART   local chart (directory or .tgz); empty: snapshot repo at GERRIT_OPERATOR_VERSION.
# GERRIT_OPERATOR_IMAGE   <repo>:<tag> loaded into kind; empty: the image of the installed release,
#                         else the chart image. Secret ci-gerrit needs an operator that creates it.
set -euo pipefail

CTX="${CTX:-kind-krci}"
NS="krci"
ARGOCD_NS="${ARGOCD_NS:-argocd}"
HOST="gerrit-krci.127.0.0.1.nip.io"
RELEASE="gerrit-operator"
KUBECTL="kubectl --context $CTX"
HELM="helm --kube-context $CTX"
HERE="$(cd "$(dirname "$0")/.." && pwd)"
. "$HERE/scripts/lib/coredns.sh"
. "$HERE/scripts/lib/ca.sh"

echo "==> Certificate gerrit-tls and QuickLink gerrit (ns $NS)"
$KUBECTL apply -f "$HERE/manifests/gerrit.yaml"
$KUBECTL -n "$NS" wait --for=condition=Ready certificate/gerrit-tls --timeout=120s

echo "==> CoreDNS rewrite ($HOST -> ingress-nginx)"
COREDNS_CHANGED=0
ensure_coredns_rewrite "$HOST" ingress-nginx-controller.ingress-nginx.svc.cluster.local
if [ "$COREDNS_CHANGED" = 1 ]; then
  $KUBECTL -n kube-system rollout restart deploy/coredns
  $KUBECTL -n kube-system rollout status deploy/coredns --timeout=120s
fi

echo "==> Helm release $RELEASE (ns $NS)"
ARGS=(upgrade --install "$RELEASE")
if [ -n "${GERRIT_OPERATOR_CHART:-}" ]; then
  ARGS+=("$GERRIT_OPERATOR_CHART")
else
  ARGS+=(gerrit-operator --repo https://epam.github.io/edp-helm-charts/snapshot
    --version "${GERRIT_OPERATOR_VERSION:?set GERRIT_OPERATOR_VERSION or GERRIT_OPERATOR_CHART}")
fi
ARGS+=(-n "$NS" -f "$HERE/values/gerrit.yaml")
IMAGE="${GERRIT_OPERATOR_IMAGE:-}"
if [ -z "$IMAGE" ] && $HELM list -n "$NS" -q | grep -qx "$RELEASE"; then
  IMAGE="$($HELM get values "$RELEASE" -n "$NS" -o json | python3 -I -c '
import json, sys
image = (json.load(sys.stdin) or {}).get("image") or {}
print("%s:%s" % (image["repository"], image["tag"]) if image else "")')"
fi
if [ -n "$IMAGE" ]; then
  [[ "${IMAGE##*/}" == *:* ]] || {
    echo "!! GERRIT_OPERATOR_IMAGE=$IMAGE has no tag: use <repo>:<tag>" >&2
    exit 1
  }
  ARGS+=(--set "image.repository=${IMAGE%:*}" --set "image.tag=${IMAGE##*:}")
fi
# A server dry run fails while the CRDs of the chart are not installed.
WANT=""
if $HELM list -n "$NS" --deployed -q | grep -qx "$RELEASE"; then
  WANT="$($HELM "${ARGS[@]}" --dry-run=server -o json |
    python3 -I -c 'import json,sys; print(json.load(sys.stdin)["manifest"].strip())')"
fi
if [ -n "$WANT" ] &&
  [ "$WANT" = "$($HELM get manifest "$RELEASE" -n "$NS" | python3 -I -c 'import sys; print(sys.stdin.read().strip())')" ]; then
  echo "    unchanged"
else
  $HELM "${ARGS[@]}" --wait --timeout 900s
fi

echo "==> Waiting for Gerrit to be ready and for secret ci-gerrit"
$KUBECTL -n "$NS" wait --for=jsonpath='{.status.status}'=ready gerrit/gerrit --timeout=900s
$KUBECTL -n "$NS" wait --for=create secret/ci-gerrit --timeout=300s ||
  { echo "!! no secret ci-gerrit: set GERRIT_OPERATOR_IMAGE to an operator that creates it" >&2; exit 1; }

echo "==> CA bundle custom-ca-certificates (GitLab + Gerrit)"
publish_custom_ca

echo "==> Mounting the CA bundle into codebase-operator"
# Volume and mount names of the chart value caCerts. The checksum restarts the operator on a
# new bundle: Go reads the roots one time for each process.
CA_SUM="$($KUBECTL -n "$NS" get secret custom-ca-certificates -o jsonpath='{.data.ca\.crt}' | shasum -a 256 | cut -d' ' -f1)"
OP_CN="$($KUBECTL -n "$NS" get deploy codebase-operator -o jsonpath='{.spec.template.spec.containers[0].name}')"
$KUBECTL -n "$NS" patch deploy codebase-operator --type strategic -p "{\"spec\":{\"template\":{
  \"metadata\":{\"annotations\":{\"checksum/custom-ca\":\"${CA_SUM}\"}},
  \"spec\":{
    \"volumes\":[{\"name\":\"ca-certs\",\"secret\":{\"secretName\":\"custom-ca-certificates\"}}],
    \"containers\":[{\"name\":\"${OP_CN}\",
      \"env\":[{\"name\":\"SSL_CERT_DIR\",\"value\":\"/etc/ssl/certs:/etc/ssl/custom-certs\"}],
      \"volumeMounts\":[{\"name\":\"ca-certs\",\"mountPath\":\"/etc/ssl/custom-certs\",\"readOnly\":true}]}]}}}}"
$KUBECTL -n "$NS" rollout status deploy/codebase-operator --timeout=180s

echo "==> GitServer gerrit"
if REJECTED="$($KUBECTL apply --dry-run=server -f "$HERE/manifests/gerrit-gitserver.yaml" 2>&1)"; then
  $KUBECTL apply -f "$HERE/manifests/gerrit-gitserver.yaml"
  $KUBECTL -n "$NS" wait --for=jsonpath='{.status.connected}'=true gitserver/gerrit --timeout=180s
else
  case "$REJECTED" in
    *"secretRef is not supported with gitProvider gerrit"*) echo "    (skip) $REJECTED" ;;
    *) echo "!! $REJECTED" >&2; exit 1 ;;
  esac
fi

echo "==> Argo CD: TLS certificate and repo-creds for $HOST"
CM_PATCH="$($KUBECTL -n "$NS" get secret gerrit-tls -o json | HOST="$HOST" python3 -I -c '
import base64, json, os, sys
crt = base64.b64decode(json.load(sys.stdin)["data"]["tls.crt"]).decode()
print(json.dumps({"data": {os.environ["HOST"]: crt}}))')"
$KUBECTL -n "$ARGOCD_NS" patch cm argocd-tls-certs-cm --type merge -p "$CM_PATCH"
# Server-side apply: no last-applied annotation with a copy of the token.
$KUBECTL -n "$NS" get secret ci-gerrit -o json | HOST="$HOST" ARGOCD_NS="$ARGOCD_NS" python3 -I -c '
import base64, json, os, sys
data = json.load(sys.stdin)["data"]
b64 = lambda s: base64.b64encode(s.encode()).decode()
print(json.dumps({
  "apiVersion": "v1", "kind": "Secret",
  "metadata": {"name": "gerrit-creds", "namespace": os.environ["ARGOCD_NS"],
               "labels": {"argocd.argoproj.io/secret-type": "repo-creds"}},
  "data": {"type": b64("git"), "url": b64("https://%s/" % os.environ["HOST"]),
           "username": data["username"], "password": data["token"]}}))' |
  $KUBECTL apply --server-side --force-conflicts --field-manager=gerrit-up -f -

echo ""
echo "==> gerrit-up done: https://$HOST (ns $NS). Validate: make gerrit-check"

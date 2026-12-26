# CA bundle of the self-signed Git servers: secret custom-ca-certificates (key ca.crt) in ns $NS.
# Sourced; requires KUBECTL and NS.
#   publish_custom_ca          GitLab CA (secret $GL_NS/gitlab-tls) + Gerrit CA (secret $NS/gerrit-tls),
#                              each when present; then restart_ca_consumers.
#   restart_ca_consumers SUM   Restarts the Deployments that mount the secret (chart value caCerts): Go
#                              reads the roots one time for each process. No-op when the annotation
#                              testbed/ca-restarted-for of the secret is SUM.

restart_ca_consumers() {
  local deploy deploys
  [ "$($KUBECTL -n "$NS" get secret custom-ca-certificates \
    -o jsonpath='{.metadata.annotations.testbed/ca-restarted-for}')" != "$1" ] || return 0
  deploys="$($KUBECTL -n "$NS" get deploy -o json | python3 -I -c '
import json, sys
for d in json.load(sys.stdin)["items"]:
    volumes = d["spec"]["template"]["spec"].get("volumes") or []
    if any((v.get("secret") or {}).get("secretName") == "custom-ca-certificates" for v in volumes):
        print(d["metadata"]["name"])')"
  for deploy in $deploys; do
    $KUBECTL -n "$NS" rollout restart "deploy/$deploy"
    $KUBECTL -n "$NS" rollout status "deploy/$deploy" --timeout=180s
  done
  $KUBECTL -n "$NS" annotate secret custom-ca-certificates --overwrite "testbed/ca-restarted-for=$1" >/dev/null
}

publish_custom_ca() {
  local dir sum
  dir="$(mktemp -d)"
  {
    $KUBECTL -n "${GL_NS:-gitlab}" get secret gitlab-tls --ignore-not-found -o jsonpath='{.data.tls\.crt}' | base64 -d
    $KUBECTL -n "$NS" get secret gerrit-tls --ignore-not-found -o jsonpath='{.data.tls\.crt}' | base64 -d
  } >"$dir/ca.crt"
  [ -s "$dir/ca.crt" ] || { echo "!! no CA certificate found (gitlab-tls, gerrit-tls)" >&2; rm -rf "$dir"; return 1; }
  $KUBECTL -n "$NS" create secret generic custom-ca-certificates --from-file=ca.crt="$dir/ca.crt" \
    --dry-run=client -o yaml | $KUBECTL apply -f -
  sum="$(shasum -a 256 "$dir/ca.crt" | cut -c1-64)"
  rm -rf "$dir"
  restart_ca_consumers "$sum"
}

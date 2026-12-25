# CA bundle of the self-signed Git servers: secret custom-ca-certificates (key ca.crt) in ns $NS.
# Sourced; requires KUBECTL and NS.
#   publish_custom_ca   GitLab CA (secret $GL_NS/gitlab-tls) + Gerrit CA (secret $NS/gerrit-tls),
#                       each when present.

publish_custom_ca() {
  local dir
  dir="$(mktemp -d)"
  {
    $KUBECTL -n "${GL_NS:-gitlab}" get secret gitlab-tls --ignore-not-found -o jsonpath='{.data.tls\.crt}' | base64 -d
    $KUBECTL -n "$NS" get secret gerrit-tls --ignore-not-found -o jsonpath='{.data.tls\.crt}' | base64 -d
  } >"$dir/ca.crt"
  [ -s "$dir/ca.crt" ] || { echo "!! no CA certificate found (gitlab-tls, gerrit-tls)" >&2; rm -rf "$dir"; return 1; }
  $KUBECTL -n "$NS" create secret generic custom-ca-certificates --from-file=ca.crt="$dir/ca.crt" \
    --dry-run=client -o yaml | $KUBECTL apply -f -
  rm -rf "$dir"
}

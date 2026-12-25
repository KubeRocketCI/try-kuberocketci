# Gerrit over HTTPS

Optional Git server next to GitLab. Run after `SNAPSHOT=true make testbed`: Gerrit over HTTPS
needs a codebase-operator whose GitServer CRD accepts `secretRef` for Gerrit, and Git tasks of
edp-tekton 0.31.0 or later.

```bash
make gerrit-up GERRIT_OPERATOR_IMAGE=<repo>:<tag>   # image already loaded into kind
make gerrit-check
```

`GERRIT_OPERATOR_IMAGE` is required while the chart image does not create the secret
`ci-gerrit`.

| Item | Value |
|---|---|
| Namespace | `krci` |
| Host | `gerrit-krci.127.0.0.1.nip.io`; CoreDNS rewrite to the ingress-nginx controller |
| CA | Certificate `gerrit-tls` (self-signed, 10 years) |
| CA bundle | Secret `custom-ca-certificates`, key `ca.crt`: GitLab CA + Gerrit CA (`scripts/lib/ca.sh`) |
| codebase-operator | Bundle mounted at `/etc/ssl/custom-certs`, in `SSL_CERT_DIR` |
| Tekton Git tasks | Mount the bundle themselves |
| GitServer secret | `ci-gerrit` (`username`, `token`, `secretString`), made by gerrit-operator |
| Argo CD | `argocd-tls-certs-cm` key = host; repo-creds secret `gerrit-creds` |

Login in the web UI does not work: `AUTH_TYPE=OAUTH` with placeholder Keycloak values
(`values/gerrit.yaml`). Git and REST work with the CI user.

The platform chart values list no `gerrit` in `global.gitProviders`: no Gerrit triggers or
pipelines are installed.

# Gerrit over HTTPS

Optional Git server next to GitLab. Run after `SNAPSHOT=true make testbed`: Gerrit over HTTPS
needs a codebase-operator whose GitServer CRD has `spec.url`, and an edp-tekton chart (0.31.0 or
later) with the values key `gitServers.<name>.url`.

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
| codebase-operator, interceptor, reporter, gitfusion | Chart value `caCerts`: bundle mounted at `/etc/ssl/custom-certs`, in `SSL_CERT_DIR`. `gerrit-up` restarts them when the bundle changes. Snapshot mode only |
| Tekton Git tasks and status tasks | Mount the bundle themselves |
| GitServer secret | `ci-gerrit` (`username`, `token`, `secretString`), made by gerrit-operator |
| Argo CD | `argocd-tls-certs-cm` key = host; repo-creds secret `gerrit-creds` |

Login in the web UI does not work: `AUTH_TYPE=OAUTH` with placeholder Keycloak values
(`values/gerrit.yaml`). Git and REST work with the CI user.

## Pipelines

The default platform values list no `gerrit` in `global.gitProviders`. The overlay
`values/snapshot/local-gerrit.yaml` adds the Gerrit triggers, pipelines and the GitServer
`gerrit`. It needs an edp-tekton chart with the Task `gerrit-set-review`.

```bash
make gerrit-pipelines
make gerrit-pipelines SNAP_OVERLAY=values/snapshot/local-github-app.yaml   # GitHub App test cluster
```

- The Helm release takes over the GitServer `gerrit`, the EventListener `edp-gerrit` and its
  Ingress from `gerrit-up`. Run the target again after each `gerrit-up`.
- The upgrade resets the patched Tasks. The target runs `gitlab-integrate` and
  `argocd-integrate` after it.
- An upgrade of edp-tekton without the overlay deletes the GitServer `gerrit`: run
  `make gerrit-up` again.
- GitLab over HTTPS: new Argo CD deploys need repo-creds for `https://gitlab.127.0.0.1.nip.io/`
  and the GitLab certificate in `argocd-tls-certs-cm`. `argocd-integrate` adds both.
- Images go to the GitLab registry: create the GitLab project `krci/<codebase>` before the first
  build of a Gerrit codebase. Without it the push fails with `UNAUTHORIZED`.

# Gerrit over HTTPS

Optional Git server next to GitLab. Run after `SNAPSHOT=true make testbed`.

```bash
make gerrit-up          # gerrit-operator chart GERRIT_OPERATOR_VERSION, snapshot repo
make gerrit-check
make gerrit-pipelines   # see Pipelines
```

Unreleased gerrit-operator build: `GERRIT_OPERATOR_CHART=<dir or .tgz>` and
`GERRIT_OPERATOR_IMAGE=<repo>:<tag>` (image already loaded into kind). Pass them on each
`gerrit-up`: without them the target installs the published chart and its image.

| Item | Value |
|---|---|
| Namespace | `krci` |
| Host | `gerrit-krci.127.0.0.1.nip.io`; CoreDNS rewrite to the ingress-nginx controller |
| CA | Certificate `gerrit-tls` (self-signed, 10 years) |
| CA bundle | Secret `custom-ca-certificates`, key `ca.crt`: GitLab CA + Gerrit CA (`scripts/lib/ca.sh`) |
| codebase-operator, interceptor, reporter, gitfusion | Chart value `caCerts`: bundle mounted at `/etc/ssl/custom-certs`, in `SSL_CERT_DIR`. `gerrit-up` restarts them when the bundle changes |
| Tekton Git tasks and status tasks | Mount the bundle themselves |
| GitServer secret | `ci-gerrit` (`username`, `token`, `secretString`), made by gerrit-operator |
| Argo CD | `argocd-tls-certs-cm` key = host; repo-creds secret `gerrit-creds` |
| SSH | Off. `gerrit-check` fails on a Service port other than `ui`, on a Secret `gerrit-admin` or `*-sshkey`, and when `sshd.listenAddress` is not `off` |

Login in the web UI does not work: `AUTH_TYPE=OAUTH` with placeholder Keycloak values
(`values/gerrit.yaml`). Git and REST work with the CI user.

## Pipelines

The default platform values list no `gerrit` in `global.gitProviders`. The overlay
`values/snapshot/local-gerrit.yaml` adds the Gerrit triggers, pipelines and the GitServer
`gerrit`.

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
- Images go to the GitLab registry: create the GitLab project `krci/<codebase>` before the first
  build of a Gerrit codebase. Without it the push fails with `UNAUTHORIZED`.

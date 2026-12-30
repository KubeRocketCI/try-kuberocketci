# Self-hosted GitLab + edp-tekton webhook integration

How a Merge Request in the in-cluster, self-hosted GitLab triggers a KubeRocketCI
Tekton pipeline through the **edp-tekton GitLab EventListener** and the **`gitlab`
ClusterInterceptor**. This documents how the integration is wired in this repo.

For the broader install design, see [architecture.md](architecture.md). To run a
codebase's CI in **GitLab CI instead of Tekton** (`ciTool: gitlab`), see
[gitlab-ci.md](gitlab-ci.md).

## The webhook path

```
GitServer CR + ci-gitlab secret
        │  (codebase-operator reconciles)
        ▼
GitLab project webhook  ──HTTPS──▶  edp-gitlab EventListener (ingress)
                                            │
                                   gitlab ClusterInterceptor
                                   (validates X-Gitlab-Token, filters events)
                                            │
                                   TriggerTemplate (review | build)
                                            ▼
                                   Tekton PipelineRun  ──▶ Tekton Results
```

In words: the **codebase-operator** creates a per-project webhook in GitLab using
the `GitServer` + token. GitLab POSTs MR/note events to the EventListener's ingress
host. The `gitlab` ClusterInterceptor validates the `X-Gitlab-Token` shared secret
and filters event types; the matching `Trigger` spawns the PipelineRun.

## How the integration is wired

The load-bearing details:

- **The EventListener is created per-GitServer by the codebase-operator, not by
  `gitProviders`.** Adding `gitlab` to `global.gitProviders` only renders the
  gitlab `TriggerBinding`/`TriggerTemplate` resources. The EventListener
  (`edp-gitlab`), its Ingress (`event-listener-gitlab`, host
  `el-gitlab-krci.<wildcard>`), and Service (`el-edp-gitlab:8080`) are created when
  the GitServer's `spec.webhookUrl` is left empty.

- **HTTPS Git, the default of 3.18.** In snapshot mode the `GitServer` has
  `url` and `secretRef` (`values/snapshot/edp-tekton.yaml`): Git and the API use HTTPS with
  the token. Release mode (`values/edp-install.yaml`, 3.17) uses SSH:
  `nameSshKeySecret`, `gitUser`, `sshPort`.

- **One secret carries everything.** The `ci-gitlab` secret holds `token`,
  `username`, and **`secretString`** — the latter is the webhook `X-Gitlab-Token`
  the ClusterInterceptor validates. The operator sets the same value as the webhook
  token in GitLab. There is **no** per-EventListener secret. The SSH key `id_rsa`
  is only for release mode and for a rollback to SSH (see
  [Argo CD SSH credential](#argo-cd-ssh-credential)).

- **A dedicated CI/CD user, not root.** `ci-gitlab` belongs to user `krci-ci`
  (**KRCI CI/CD**) with the Git Server prerequisites: Maintainer on group `krci`
  and personal access token `krci` with scope `api`. It also has SSH key `krci`
  (`id_rsa` above). Root
  (**Administrator**) is the UI login and runs bootstrap through `gitlab-rails`
  (instance settings, group `krci`, group deploy tokens, the instance runner).
  See [GitLab users](#gitlab-users).

- **HTTPS is mandatory.** The operator's GitLab REST client always uses `https://`
  (`spec.url` of the `GitServer` accepts `https://` only). HTTP-only GitLab fails with
  *"server gave HTTP response to HTTPS client."* GitLab therefore serves TLS with a
  self-signed cert (`secret/gitlab-tls`), and the operator trusts that CA through the
  chart value `caCerts`. See [CA trust](#ca-trust).
  `skipWebhookSSLVerification` covers only webhooks, **not** the API client — the CA
  is required.

- **SSH on a fixed port.** The GitLab Service exposes `32222 → 22`. For the SSH
  `GitServer` of release mode the operator's connection check and clones dial this port of
  the GitLab host; the Argo CD SSH repo-creds use the same port.

- **GitLab blocks local-network webhooks by default.** It is enabled
  programmatically via the application setting
  `allow_local_requests_from_web_hooks_and_services = true`.

- **Trigger events.** The operator's webhook fires on **merge_request + note**
  events (`push_events: false`). So the trigger is opening/updating/merging an MR,
  not a bare push.

### Argo CD SSH credential

`argocd-integrate` adds or removes the SSH repo-creds `argocd/gitlab-creds` and the GitLab
host key, by the `GitServer` `gitlab`:

| `GitServer` `gitlab` | SSH repo-creds and host key |
|---|---|
| `nameSshKeySecret` (release mode, rollback to SSH) | added, from `ci-gitlab/id_rsa` |
| `secretRef` | removed |

The removal stops while an Application or ApplicationSet has an SSH URL of this GitLab: the script
prints the names and fails. Rewrite an ApplicationSet when no deploy runs; its
Applications follow:

```bash
kubectl --context kind-krci -n krci get applicationset <name> -o json |
  jq '.spec |= walk(if type == "string" then gsub("ssh://git@gitlab.127.0.0.1.nip.io:32222/(?<p>[A-Za-z0-9_./-]+?)(\\.git)?(?![A-Za-z0-9_./-])"; "https://gitlab.127.0.0.1.nip.io/\(.p).git") else . end)' |
  kubectl --context kind-krci replace -f -
```

For an Application without an ApplicationSet, edit its `repoURL`.

## The review / build split

Two `Trigger` CRs on the EventListener split the lifecycle by MR action:

| Trigger | Fires on | Result |
|---|---|---|
| `gitlab-review` | MR `open` / `reopen` / `update` (+ note hooks) | review PipelineRun (lint, test, **sonar**) |
| `gitlab-build` | MR action `merge` | build PipelineRun (kaniko push, image stream update) |

So **merging the MR — not a separate push — kicks the build**. The path is:
MR → webhook → `edp-gitlab` EventListener → gitlab interceptor → review PipelineRun,
recorded in Tekton Results.

## GitLab omnibus configuration notes

Running GitLab CE as a single omnibus pod inside `kind` requires several non-obvious
settings:

- `grafana['enable']` was removed in omnibus 16.0+ and breaks `gitlab-ctl
  reconfigure` if set — leave it out.
- `/etc/gitlab` **must** be on a PVC — it holds the DB encryption keys, so without
  it a restart rotates the secrets and breaks the database.
- `progressDeadlineSeconds` must be raised (first boot is slow) so the Deployment
  rollout doesn't trip `rollout status`.
- `/-/health` is blocked for the kubelet's probe source unless the pod network is
  added to GitLab's `monitoring_whitelist`.

## Container registry: reuse GitLab's bundled registry

GitLab's own Container Registry doubles as KRCI's image registry, avoiding a
separate Harbor/Nexus:

- **Enabled** in `manifests/gitlab.yaml`: `registry['enable'] = true`,
  `registry_external_url 'https://gitlab.127.0.0.1.nip.io:5050'`, registry nginx
  using the `gitlab-tls` cert; the Service exposes `5050`. In-cluster build pods
  reach it via the CoreDNS rewrite (gitlab host → gitlab svc).
- **Registry type:** KRCI has no "gitlab" type (only ecr/harbor/dockerhub/
  openshift/nexus/ghcr), so it's declared as **harbor** (generic private registry).
  kaniko pushes `<url>/<space>/<codebase>`; with `space=krci` the image is
  `…/krci/<codebase>`, mapping to that codebase's own GitLab project registry.
- **Auth:** a `krci`-group **deploy token** (read+write registry) →
  `secret/kaniko-docker-config` (`dockerconfigjson`, mounted at `/kaniko/.docker`).
- **TLS:** kaniko trusts the self-signed registry via
  `edp-tekton.kaniko.customCert = true` (reads the CA from
  `secret/custom-ca-certificates`).
- **Config plumbing:** `global.dockerRegistry` (type/url/space) flows into
  `krci-config` (`container_registry_host`/`space`/`type`), read by the kaniko task.

## CA trust

One secret, `custom-ca-certificates` (key `ca.crt`), holds the CA certificates of the
self-signed Git servers. `gitlab-up` makes it before `make krci`; `gerrit-up` adds the
Gerrit CA.

| Consumer | Snapshot mode | Release mode (3.17) |
|---|---|---|
| codebase-operator | `caCerts` | `codebase-operator.caCerts` |
| interceptor | `interceptor.caCerts` | no CA |
| reporter | `reporter.caCerts` | `edp-tekton.reporter.extraVolumes`, cm `gitlab-ca` |
| gitfusion | `caCerts` | `gitfusion.volumes`, cm `gitlab-ca` |
| kaniko | `kaniko.customCert` | `edp-tekton.kaniko.customCert` |
| Git tasks, status tasks | no value: they mount the secret when it exists | no CA |

- The Pods with `caCerts` do not start without the secret.
- The Pods read the CA at start. `gitlab-up` and `gerrit-up` restart the Deployments that
  mount the secret when its content changes.
- After a restart of the interceptor, the EventListeners refuse its new certificate for up to
  1 minute and drop webhook events. Send the event again in GitLab.
- Release mode: the task `gitlab-set-status` of edp-tekton 0.30.0 does not report to this
  GitLab (SSH URL with a port, no CA), so the review and build pipelines fail.
  `make e2e` and `make e2e-java` need `SNAPSHOT=true`.
- The build tasks `maven`, `python`, `npm`, `edp-npm` and `edp-pnpm` take the CA from cm
  `gitlab-ca`: see [registry-integration.md](registry-integration.md#tls-trust).

## Related files

| File | Role |
|---|---|
| `manifests/gitlab.yaml` | Self-hosted GitLab CE (HTTPS, single pod, registry on `:5050`) |
| `scripts/gitlab-up.sh` | Pre-KRCI: deploy GitLab + bootstrap creds/secrets + CoreDNS |
| `scripts/gitlab-integrate.sh` | Post-KRCI: SSH known-hosts pin (snapshot operator; used by an SSH `GitServer` only) + build task patches + GitOps repo |
| `values/edp-install.yaml` | Release mode: `edp-tekton.gitServers.gitlab` (SSH), registry, CA |
| `values/snapshot/edp-tekton.yaml` | Snapshot mode: `gitServers.gitlab` (HTTPS), CA |

## GitLab users

Every GitLab bootstrap step runs a script from `scripts/gitlab-rails/` through
`gl_rails` (`scripts/lib/gitlab.sh`):

- Parameters go in as `KEY=VALUE`, exposed as env `GR_<KEY>`. `@PATH` uploads a local
  file.
- The result comes back as one JSON line. Errors print the Ruby message and stop the
  script.

`onboard_gitlab_user` wraps `user.rb`: create the user, set name and avatar, set group
access, replace the SSH key, rotate the token. It prints the new token. The caller shapes
its own Secret with `apply_secret NS NAME DIR` (one key per file; the namespace must
exist).

| User | Owner | Secret |
|------|-------|--------|
| `root` (Administrator) | `scripts/gitlab-users.sh` (name, avatar) | — |
| `krci-ci` (KRCI CI/CD) | `scripts/gitlab-users.sh` | `krci/ci-gitlab` |
| `krci-agent` (KRCI Agent) | `scripts/substrate-integrate.sh` (optional; Substrate agents) | `krci-agents/gitlab` (`token`, `basic`), `krci-agents/krci-agent-dispatcher` (`gitlab-token`) |

Add a user: one `onboard_gitlab_user` call in the script of the component that owns it,
then `apply_secret`. Re-runs rotate tokens; `ci-gitlab` keeps its webhook secret and
its SSH key (release mode and rollback only).

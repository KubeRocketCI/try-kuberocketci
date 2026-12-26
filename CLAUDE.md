# CLAUDE.md

Guidance for working in **try-kuberocketci** — a local [KubeRocketCI](https://docs.kuberocketci.io)
(KRCI) test bed: `kind` + the full platform (Git, Tekton/GitLab CI, Argo CD, SonarQube,
Prometheus, Portal) on Docker Desktop, macOS/Apple Silicon. `make help` lists everything;
[README.md](README.md) and [docs/](docs/) explain the design.

## Apple Silicon: NEVER install QEMU binfmt

This is the single most important rule for this repo.

- Docker Desktop runs **amd64** containers (amd64-only Tekton task and CI job images)
  under **Rosetta**.
- **Do NOT run `tonistiigi/binfmt --install amd64`** (or any QEMU binfmt installer). It
  replaces Rosetta with `qemu-x86_64` in the shared Docker-VM kernel. QEMU user-mode
  mis-handles Go's tagged pointers: every emulated Go binary (e.g. the x86_64 GitLab
  Runner helper) fails with `fatal error: lfstack.push` / `qemu: uncaught target signal 11`.
- The binfmt registration lives in the **VM kernel and survives `make down`**.
- **Build container images native arm64**: no `--platform linux/amd64` in
  buildkit/kaniko; multi-arch base images (`eclipse-temurin:17-jre`, not the amd64-only
  `…-jre-alpine`).
- Remove an installed QEMU x86_64 handler (Rosetta's entry takes over), then restart the
  affected workloads:
  ```bash
  docker run --privileged --rm -v /proc/sys/fs/binfmt_misc:/b alpine:3.21 \
    sh -c 'for n in qemu-x86_64 x86_64; do grep -q qemu-x86_64 /b/$n 2>/dev/null && echo -1 > /b/$n; done'
  ```

See [docs/gitlab-ci.md](docs/gitlab-ci.md).

## Commands

There is no app build/lint/unit-test step — this repo *orchestrates a cluster* via the
`Makefile`. `make help` lists every target; all are idempotent and independently runnable.

- **Stand up:** `make preflight` (RAM/tool check) → `make testbed` (~18–20 min: deps
  first, KRCI installed **last**) → `make token` (24h Portal bearer token). `make up`
  brings up only the prerequisites (cluster → ingress → cert-manager → Tekton → Argo CD).
  `SNAPSHOT=true make testbed` installs KRCI from the snapshot helm repo instead, one
  release per chart (from scratch only — `make down` to switch modes; values in
  `values/snapshot/`; re-roll one chart with `make snapshot-<chart>`; unreleased build:
  `SNAP_CHART_<chart>=<dir or .tgz>`, `SNAP_IMAGE_<chart>=<repo>:<tag>`, CRD step and chart
  dependencies in [README.md](README.md#snapshot-mode-snapshottrue)). Snapshot values enable
  the `github` provider; no GitHub App or Secret is needed to install.
  `SNAP_OVERLAY=values/snapshot/local-github-app.yaml`: RBAC for the hand-made GitServer
  Secrets of a GitHub App test cluster; pass it on every upgrade of that cluster.
- **Rebuild one piece:** any capability target (`make sonar`, `make argocd`,
  `make prometheus`, `make gitlab-up`, …) re-runs in isolation without touching the rest.
- **Inspect:** `make status` (cluster + tool URLs + Portal `.env` values) ·
  `make gitlab-status` (GitLab + GitServer + EventListener + runner + webhook state).
- **Tear down:** `make down` (deletes the kind cluster; nothing persists outside it).
- **Issue agent:** `make agent-e2e` (after `make substrate-integrate` and `make substrate-hook`).
  `kubectl-ate` is `.cache/substrate/<SUBSTRATE_VERSION>/bin/kubectl-ate`; flags go after the plugin
  name: `kubectl ate --context kind-krci get actors -a krci-agents`.
- **Gerrit (optional):** `make gerrit-up GERRIT_OPERATOR_IMAGE=<repo>:<tag>` → `make gerrit-check`;
  pipelines: `make gerrit-pipelines` (overlay `values/snapshot/local-gerrit.yaml`); see [docs/gerrit.md](docs/gerrit.md).
- **Validate (these are the "tests"):** the `make e2e*` targets under [CI paths](#ci-paths).
  Each target just runs its `scripts/*.sh`, so `bash scripts/e2e.sh` (etc.) works directly
  for one path. Full from-zero: `make down && SNAPSHOT=true make testbed && make e2e`. The Tekton
  paths fail in release mode (3.17): [docs/gitlab-integration.md](docs/gitlab-integration.md#ca-trust).

## Conventions

- **Idempotent, automated scripts.** Every `scripts/*.sh` is re-runnable. Provisioning
  (groups, tokens, deploy tokens, secrets) is done via the GitLab REST API and
  `gitlab-rails`, not manual steps. New automation should match this.
- **GitLab bootstrap via `gl_rails`.** Ruby lives in `scripts/gitlab-rails/*.rb`, run
  through `gl_rails` (`scripts/lib/gitlab.sh`); no inline `gitlab-rails runner` strings.
  GitLab users go through `onboard_gitlab_user`, owned by the component that needs them
  (KRCI: `scripts/gitlab-users.sh`). See [docs/gitlab-integration.md](docs/gitlab-integration.md#gitlab-users).
- **Deps-first / KRCI-last, baseline → integrate.** Install everything KRCI depends on
  before `make krci`; the `*-integrate` targets wire only what the chart can't express.
  See [docs/architecture.md](docs/architecture.md).
- **Documented local deviations.** Where a stock task/template can't run locally, patch
  the local copy and document why (e.g. `manifests/maven-task-gitlab.yaml`, the mirrored
  GitLab CI component). Keep deviations minimal — prefer the upstream behaviour when it works.
- **Self-signed GitLab over HTTPS.** The operator's GitLab client is HTTPS-only; the CA
  (`secret/gitlab-tls`) is trusted in several places: secret `custom-ca-certificates` through
  chart values (operator, interceptor, reporter, `gitfusion`, kaniko; release mode differs,
  see [CA trust](docs/gitlab-integration.md#ca-trust)), buildkit `SSL_CERT_FILE`, runner
  certs. Split-horizon DNS (CoreDNS rewrites) makes `gitlab.127.0.0.1.nip.io` resolve to
  the in-cluster Service for pods.
- **Portal integrations: endpoints in values, credentials in the Secret.** URLs and
  names go in the Portal `configEnv` (`values/edp-install.yaml` `krci-portal:` and
  `values/snapshot/krci-portal.yaml`, kept in sync); `make krci` applies them. The
  `*-integrate` script patches only the credential into `krci-portal-secret` and
  restarts the Portal on a change. No `kubectl patch` of `portal-config`.
- **Packages: publish per project, resolve per group.** Every language publishes to its
  own GitLab project registry and resolves from the `krci` group registry (there is no
  Nexus here). Two layers: a `gitlab-*-settings` ConfigMap we own via
  `tekton.configs.*ConfigMap`, plus a task patch for what that config language can't
  express (`CI_PROJECT_ID`, TLS trust). See
  [docs/registry-integration.md](docs/registry-integration.md).
- **GitLab commits/tags API.** The e2e scripts create branches/commits through the
  commits/tags API (gitaly OperationService), without a working tree.

## CI paths

- **Tekton** (default): `make e2e` (Go) and `make e2e-java` (Java/Maven → GitLab Package
  Registry). Codebase `ciTool: tekton`; webhook → EventListener → PipelineRun.
  (`e2e-java`'s registry/Maven tasks pass; its kaniko **image** build is a known
  arm64 base-image limitation — `manifests/sample-java-codebase.yaml`,
  `gitlab-maven-settings.yaml`, `maven-task-gitlab.yaml`, `scripts/e2e-java.sh`.)
- **GitLab CI** (`ciTool: gitlab`, multi-CI): `make gitlab-ci && make e2e-gitlabci`
  (`gitlab-ci` = install the runner + onboard the app). The operator skips the Tekton
  EventListener and injects a
  `.gitlab-ci.yml` that uses the mirrored `kuberocketci/ci-java17-mvn` component; jobs run
  on the in-cluster GitLab Runner. See [docs/gitlab-ci.md](docs/gitlab-ci.md).

## Browser / screenshots

For portal screenshots or headless browser automation, use a self-contained Node.js script in a temp dir — **do not use the Playwright MCP server** (it adds ~10× latency):

```bash
W=$(mktemp -d "$TMPDIR/pw.XXXXXX")
npm --prefix "$W" i playwright
npm --prefix "$W" exec -- playwright install chromium-headless-shell
node "$W/run.mjs"
```

- No `cd`, no `npm init`: `npm --prefix` creates `$W/package.json`; `npm init` without a `cd`
  writes into the current directory's `package.json`.
- Keep scripts in `$W`. ESM resolves `playwright` from the script's directory; elsewhere the
  import fails with `ERR_MODULE_NOT_FOUND`.
- Run `playwright install` even with a cached browser. Each `playwright` version pins one
  browser revision; a mismatch fails at launch with `Executable doesn't exist at …`. The
  install is a no-op when the revision is cached.

If `@playwright/mcp` is configured, prefer the above approach for any multi-step capture task.

## Working here

- **Repo layout** — everything is driven by the `Makefile` (version pins + namespace
  vars are the `?=` variables at the top, lines ~8–54):
  - `scripts/lib/gitlab.sh` + `scripts/gitlab-rails/*.rb` — GitLab bootstrap engine.
  - `scripts/*.sh` — idempotent provisioning + validation: `*-up.sh` (deploy),
    `*-integrate.sh` (post-KRCI wiring), `e2e*.sh` (the "tests"),
    `gitlab-ci-onboard.sh` / `gitlab-runner.sh`.
  - `manifests/*.yaml` — raw k8s/CR YAML the scripts apply (sample codebases, Tekton
    tasks, secrets, configmaps).
  - `values/*.yaml` — Helm values (`edp-install`, `argo-cd`, `kube-prometheus-stack`,
    `sonarqube`, `gitlab-runner`).
  - `kind/cluster.yaml` — the kind cluster config (host ports 80/443 → localhost).
  - `docs/` — design docs (`architecture.md`, `gitlab-ci.md`, `gitlab-integration.md`,
    `registry-integration.md`).

- `kubectl` context is `kind-krci`; namespaces: `krci` (platform), `gitlab`,
  `gitlab-runner`, `sonar`, `argocd`, `monitoring`, `tekton-pipelines`; optional: `dependency-track`
  (`make deptrack`), `defectdojo` + `trivy-system` (`make defectdojo`), `krci-security`
  (krci-security-operator, `make defectdojo-integrate`; credentials `krci/ci-defectdojo`,
  `krci-security/defectdojo-credentials`, the latter kept when present).
- The shell is **zsh** — it does NOT word-split unquoted `$VAR`; for `kubectl --context …`
  in a variable, call `kubectl` directly or run the block under `bash -s`.
- GitLab first boot is slow (3–6 min) and `make e2e` ~12 min — give long-running targets
  generous timeouts rather than assuming a hang.

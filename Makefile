# KubeRocketCI local test harness — kind + KubeRocketCI on Docker Desktop (macOS).
# Run `make help` for the workflow. Typical first run:  SNAPSHOT=true make testbed
SHELL := /bin/bash
.ONESHELL:
.DEFAULT_GOAL := help

# ---- config -----------------------------------------------------------------
CLUSTER            ?= krci
CTX                ?= kind-$(CLUSTER)
# Kubernetes version = the kind node image; digest from the kind release notes image list
# (https://github.com/kubernetes-sigs/kind/releases). Requires kind >= 0.32.
KIND_NODE_IMAGE    ?= kindest/node:v1.37.0@sha256:a1ed56cfb0e7b93589bdf97c8cd566405a265939e3620fc4f5de89adff580ae5
NS                 ?= krci
WILDCARD           ?= 127.0.0.1.nip.io
EDP_VERSION        ?= 3.17.0
# Lowest edp-install that values/edp-install.yaml supports (GitServer `url` + `secretRef`, `caCerts`).
EDP_MIN_VERSION    := 3.18.0
HELM_REPO_NAME     ?= epamedp
HELM_REPO_URL      ?= https://epam.github.io/edp-helm-charts/stable
# ingress-nginx is retired upstream; this is the final release. Its support table ends at
# k8s 1.35; it uses the stable networking.k8s.io/v1 API only.
INGRESS_NGINX_REF  ?= controller-v1.15.1
# Supported k8s: 1.33-1.36.
CERT_MANAGER_VER   ?= v1.21.2
CERT_MANAGER_MANIFEST ?= https://github.com/cert-manager/cert-manager/releases/download/$(CERT_MANAGER_VER)/cert-manager.yaml
# Argo CD (KRCI CD engine); Argo CD 3.6 is tested on k8s 1.34-1.37. Chart >= 10 defaults
# global.networkPolicy.create=true; values/argo-cd.yaml (single instance) sets it false.
ARGOCD_REPO_NAME   ?= argo
ARGOCD_REPO_URL    ?= https://argoproj.github.io/argo-helm
ARGOCD_CHART_VERSION ?= 10.20.14
ARGOCD_NS          ?= argocd
# Pipelines: the v1.6 LTS line KubeRocketCI docs validate edp-tekton against, latest patch.
# Triggers/interceptors: current release. Manifests come from the GitHub release assets;
# the legacy storage.googleapis.com/tekton-releases bucket is frozen at Pipelines v1.6.0 /
# Triggers v0.34.0.
TEKTON_PIPELINE    ?= https://github.com/tektoncd/pipeline/releases/download/v1.6.7/release.yaml
TEKTON_TRIGGERS    ?= https://github.com/tektoncd/triggers/releases/download/v0.37.1/release.yaml
TEKTON_INTERCEPT   ?= https://github.com/tektoncd/triggers/releases/download/v0.37.1/interceptors.yaml
# Tekton Results — KRCI manifest copied verbatim from edp-cluster-add-ons
# (clusters/core/addons/tekton/results.yaml): api-config ConfigMap included, TLS disabled.
# DB: manifests/tekton-results-postgres.yaml fulfils the manifest's Postgres contract.
TEKTON_RESULTS_MANIFEST ?= manifests/tekton-results.yaml
TEKTON_NS          ?= tekton-pipelines
# kube-prometheus-stack. Chart 90 renamed the serviceMonitor auth/tls keys;
# values/kube-prometheus-stack.yaml uses none of them.
# metrics-server (metrics.k8s.io: kubectl top, HPA, Portal resource usage). Chart 3.14.0 =
# metrics-server v0.9.0.
METRICS_SERVER_REPO_NAME ?= metrics-server
METRICS_SERVER_REPO_URL  ?= https://kubernetes-sigs.github.io/metrics-server/
METRICS_SERVER_CHART_VERSION ?= 3.14.0
METRICS_SERVER_NS  ?= kube-system
PROM_REPO_NAME     ?= prometheus-community
PROM_REPO_URL      ?= https://prometheus-community.github.io/helm-charts
PROM_CHART_VERSION ?= 91.5.2
MONITORING_NS      ?= monitoring
# SonarQube (KRCI code-quality engine); chart kubeVersion >= 1.24. The community-branch-plugin
# + webapp pins in values/sonarqube.yaml track the SonarQube image version; bump together.
# DB: manifests/sonar-postgres.yaml. sonar-operator + its CRs add the quality gate / ci-user.
SONAR_REPO_NAME    ?= sonarqube
SONAR_REPO_URL     ?= https://SonarSource.github.io/helm-chart-sonarqube
SONAR_CHART_VERSION ?= 2026.6.1000
SONAR_OPERATOR_VERSION ?= 3.5.0
SONAR_NS           ?= sonar
# Extra CA the Substrate egress gateway trusts for upstream TLS (<ns>/<configmap>, key gitlab-ca.crt); empty: none.
SUBSTRATE_EGRESS_CA ?= krci/gitlab-ca
# Substrate release: checkout tag, image tag (ghcr.io/agent-substrate/substrate) and kubectl-ate version.
SUBSTRATE_VERSION  ?= v1.0.1
# krci-agent-dispatcher on the Substrate landing zone (substrate-integrate): chart version = image
# tag (epamedp/krci-agent-dispatcher); the chart pins the harness image and the agent images.
# Snapshot repo only until a stable release.
AGENT_DISPATCHER_VERSION ?= 0.1.0-SNAPSHOT.46
# Unreleased dispatcher build, both empty by default: AGENT_DISPATCHER_CHART = local chart directory
# (<repo>/deploy-templates), AGENT_DISPATCHER_IMAGE = <repo>:<tag> loaded into kind. Steps: README.
AGENT_DISPATCHER_CHART ?=
AGENT_DISPATCHER_IMAGE ?=
# Dependency-Track (KRCI SCA backend: `krci sca`, Portal SCA tab, the security pipeline's
# cdxgen upload). Chart pin matches edp-cluster-add-ons clusters/core/addons/dependency-track.
# DB: manifests/deptrack-postgres.yaml.
DEPTRACK_REPO_NAME ?= dependency-track
DEPTRACK_REPO_URL  ?= https://dependencytrack.github.io/helm-charts
DEPTRACK_CHART_VERSION ?= 0.41.0
DEPTRACK_NS        ?= dependency-track
# DefectDojo (KRCI findings store: the security pipeline's Trivy/Grype upload, krci-security-operator,
# Portal security views). Chart 1.9.70 = DefectDojo 3.5.200, the version the Portal and
# krci-security-operator are tested with.
# DB + broker: the chart's bundled PostgreSQL and Valkey.
# DEFECTDOJO_CLUSTER_NAME = clusterName of krci-security-operator (default in-cluster); must equal
# the spec.clusterName of the Stages: the Portal finds the runtime findings of an Environment by it.
DEFECTDOJO_REPO_NAME ?= defectdojo
DEFECTDOJO_REPO_URL  ?= https://raw.githubusercontent.com/DefectDojo/django-DefectDojo/helm-charts
DEFECTDOJO_CHART_VERSION ?= 1.9.70
DEFECTDOJO_NS      ?= defectdojo
DEFECTDOJO_SECURITY_NS ?= krci-security
DEFECTDOJO_CLUSTER_NAME ?= in-cluster
# Trivy Operator (report CRs krci-security-operator imports into DefectDojo), installed by
# `make defectdojo`. Chart pin + values match edp-cluster-add-ons clusters/core/addons/trivy-operator.
TRIVY_OPERATOR_REPO_NAME ?= aquasecurity
TRIVY_OPERATOR_REPO_URL  ?= https://aquasecurity.github.io/helm-charts
TRIVY_OPERATOR_CHART_VERSION ?= 0.37.0
TRIVY_OPERATOR_NS  ?= trivy-system
# krci-security-operator (imports the Trivy reports into DefectDojo), installed by
# `make defectdojo-integrate` in DEFECTDOJO_SECURITY_NS from the stable repo. Unreleased build, both
# empty by default: SECURITY_OPERATOR_CHART = local chart directory (<repo>/deploy-templates),
# SECURITY_OPERATOR_IMAGE = <repo>:<tag> loaded into kind.
SECURITY_OPERATOR_VERSION ?= 0.4.0
SECURITY_OPERATOR_CHART ?=
SECURITY_OPERATOR_IMAGE ?=
# Gerrit + gerrit-operator (`make gerrit-up`, snapshot repo). Unreleased build, both empty by
# default: GERRIT_OPERATOR_CHART = local chart (directory or .tgz), GERRIT_OPERATOR_IMAGE =
# <repo>:<tag> loaded into kind.
GERRIT_OPERATOR_VERSION ?= 2.28.0-SNAPSHOT.10
GERRIT_OPERATOR_CHART ?=
GERRIT_OPERATOR_IMAGE ?=
# Images `preload` pulls into the host docker cache (survives `make down`) and loads into
# the node, whose containerd cache dies with the cluster (GitLab CE is ~3GB). Parsed from
# the manifest: the image pin lives in one place.
PRELOAD_IMAGES     ?= $(shell awk '/image: gitlab\/gitlab-ce/{print $$2}' manifests/gitlab.yaml)
# LOCAL-ONLY GitLab root password, seeded on first install. GitLab rejects passwords
# containing the app name ("gitlab") or the username ("root") as "commonly used".
GITLAB_ROOT_PASSWORD ?= KrciLocal_2026!
# GitLab Runner (Kubernetes executor) for the GitLab CI path (Codebase ciTool=gitlab);
# KubeRocketCI bundles no runner. Chart appVersion must match the GitLab CE major.minor in
# manifests/gitlab.yaml.
GITLAB_RUNNER_CHART_VERSION ?= 0.94.3
# Envoy Gateway (Gateway API traffic engine; Portal Networking tab). The gateway-helm OCI
# chart installs the Gateway API + Envoy Gateway CRDs and the controller, no GatewayClass:
# `make envoy` applies manifests/envoy-gatewayclass.yaml. v1.9.x: Gateway API v1.6.1;
# k8s 1.33-1.36.
ENVOY_GATEWAY_VERSION ?= v1.9.1
ENVOY_GATEWAY_NS      ?= envoy-gateway-system
VALUES             ?= values/edp-install.yaml
# Snapshot mode (`SNAPSHOT=true make testbed`): KRCI from the snapshot helm repo, one release
# per chart (the edp-install umbrella renders only the shared base, all subcharts disabled);
# the per-chart layout of edp-delivery-gitops/tekton/dev. From scratch only: one mode per
# cluster, `make down` to switch. Latest snapshot (--devel) unless
# SNAP_VERSION_<chart>=x.y.z-SNAPSHOT.n is set.
# Optional: SNAP_CHART_<chart> = local chart (.tgz, or directory with its dependencies in charts/);
# SNAP_IMAGE_<chart> = <repo>:<tag> loaded into kind, not for edp-install.
SNAPSHOT             ?= false
# Extra values files (space-separated) for every per-chart snapshot release, applied last.
SNAP_OVERLAY         ?=
SNAP_HELM_ARGS       ?=
SNAP_HELM_REPO_NAME  ?= epamedp-snapshot
SNAP_HELM_REPO_URL   ?= https://epam.github.io/edp-helm-charts/snapshot
# Install order: CRD-owning operators first (codebase-operator: GitServer, QuickLink,
# Codebase; cd-pipeline-operator: CDPipeline, Stage). The umbrella base (QuickLink CRs) and
# edp-tekton (GitServer CR) reference those CRDs.
SNAPSHOT_CRD_CHARTS  ?= codebase-operator cd-pipeline-operator
SNAPSHOT_CHARTS      ?= edp-tekton gitfusion krci-portal
# Snapshot mode covers edp-install and its subcharts only; sonar-operator always installs
# from the stable repo at its pin. Captured before the SNAPSHOT override below.
STABLE_HELM_REPO_NAME := $(HELM_REPO_NAME)
STABLE_HELM_REPO_URL  := $(HELM_REPO_URL)
ifeq ($(SNAPSHOT),true)
HELM_REPO_NAME := $(SNAP_HELM_REPO_NAME)
HELM_REPO_URL  := $(SNAP_HELM_REPO_URL)
VALUES         := values/snapshot/edp-install.yaml
EDP_CHART_REF    := $(or $(SNAP_CHART_edp-install),$(HELM_REPO_NAME)/edp-install)
EDP_VERSION_FLAG := $(if $(SNAP_CHART_edp-install),,--devel)
EDP_REPO_TARGET  := $(if $(SNAP_CHART_edp-install),,repo)
else
EDP_CHART_REF    := $(HELM_REPO_NAME)/edp-install
EDP_VERSION_FLAG := --version $(EDP_VERSION)
EDP_REPO_TARGET  := repo
endif
KUBECTL            := kubectl --context $(CTX)
HELM               := helm --kube-context $(CTX)
# A registry host can have a port: the tag is in the last path segment.
snap_image_tag   = $(word 2,$(subst :, ,$(lastword $(subst /, ,$(SNAP_IMAGE_$(1))))))
snap_image_repo  = $(patsubst %:$(snap_image_tag),%,$(SNAP_IMAGE_$(1)))
snap_image_flags = $(if $(SNAP_IMAGE_$(1)),$(if $(snap_image_tag),--set image.repository=$(snap_image_repo) --set-string image.tag=$(snap_image_tag),$(error SNAP_IMAGE_$(1)=$(SNAP_IMAGE_$(1)) has no tag: use <repo>:<tag>)))

# ---- meta -------------------------------------------------------------------
.PHONY: help
help: ## Show this help
	@grep -hE '^[a-zA-Z0-9_-]+:.*?## ' $(MAKEFILE_LIST) | \
	  awk 'BEGIN{FS=":.*?## "}{printf "  \033[36m%-16s\033[0m %s\n", $$1, $$2}'
	@echo ""
	@echo "Quick start:    SNAPSHOT=true make testbed && make token"
	@echo "Release mode:   make testbed EDP_VERSION=x.y.z   (edp-install $(EDP_MIN_VERSION) or later)"
	@echo "Snapshot mode:  SNAPSHOT=true make testbed   (from scratch only; one chart: make snapshot-<chart>, pin: SNAP_VERSION_<chart>=x.y.z-SNAPSHOT.n, unreleased build: SNAP_CHART_<chart>=<dir or .tgz> SNAP_IMAGE_<chart>=<repo>:<tag>)"

.PHONY: edp-version
edp-version:
ifneq ($(SNAPSHOT),true)
	@printf '%s\n' '$(EDP_MIN_VERSION)' '$(EDP_VERSION:v%=%)' | sort -VC || { echo "!! edp-install $(EDP_VERSION) is lower than $(EDP_MIN_VERSION): run SNAPSHOT=true make testbed" >&2; exit 1; }
endif

.PHONY: preflight
preflight: ## Check docker RAM + required tools
	@set -e
	for t in kind helm kubectl docker; do command -v $$t >/dev/null || { echo "missing required tool: $$t"; exit 1; }; done
	mem=$$(docker info --format '{{.MemTotal}}' 2>/dev/null || true)
	if [ -z "$${mem:-}" ] || ! [ "$${mem}" -gt 0 ] 2>/dev/null; then \
	  echo "   (warn) could not read Docker memory (is Docker running?); skipping RAM check"; \
	else \
	  gib=$$(( mem / 1024 / 1024 / 1024 )); \
	  echo "Docker MemTotal: $${gib} GiB"; \
	  if [ "$${gib}" -lt 6 ]; then \
	    echo "!! Docker has only $${gib} GiB. Give it >=8GB (Docker Desktop > Settings > Resources)."; \
	    exit 1; \
	  elif [ "$${gib}" -lt 8 ]; then \
	    echo "   (warn) <8GB; core may be tight. GitLab phase needs ~12GB."; \
	  else \
	    echo "   RAM OK for core stack (GitLab phase needs ~12GB)."; \
	  fi; \
	fi
	echo "preflight OK"

# ---- tooling ----------------------------------------------------------------
.PHONY: tools
tools: ## brew install kind
	brew install kind

# ---- cluster ----------------------------------------------------------------
.PHONY: cluster
cluster: ## Create the kind cluster (node image from KIND_NODE_IMAGE; ports 80/443 -> localhost)
	@if kind get clusters 2>/dev/null | grep -qx $(CLUSTER); then \
	  echo "cluster '$(CLUSTER)' already exists"; \
	else \
	  kind create cluster --config kind/cluster.yaml --image $(KIND_NODE_IMAGE); \
	fi
	$(KUBECTL) cluster-info

.PHONY: metrics-server
metrics-server: ## Install metrics-server (chart $(METRICS_SERVER_CHART_VERSION)) and wait for the metrics.k8s.io API
	helm repo add $(METRICS_SERVER_REPO_NAME) $(METRICS_SERVER_REPO_URL) 2>/dev/null || true
	helm repo update $(METRICS_SERVER_REPO_NAME)
	$(HELM) upgrade --install metrics-server $(METRICS_SERVER_REPO_NAME)/metrics-server \
	  --version $(METRICS_SERVER_CHART_VERSION) -n $(METRICS_SERVER_NS) \
	  -f values/metrics-server.yaml --wait --timeout 300s
	$(KUBECTL) wait --for=condition=Available apiservice/v1beta1.metrics.k8s.io --timeout=180s

.PHONY: ingress
ingress: ## Install ingress-nginx (kind provider) and wait
	$(KUBECTL) apply -f https://raw.githubusercontent.com/kubernetes/ingress-nginx/$(INGRESS_NGINX_REF)/deploy/static/provider/kind/deploy.yaml
	$(KUBECTL) -n ingress-nginx wait --for=condition=Available deploy/ingress-nginx-controller --timeout=300s
	# The controller reports Available before its admission webhook endpoints serve; the next
	# Ingress create (argocd) then fails with "connection refused". Wait for a ready endpoint.
	@echo "waiting for ingress-nginx admission webhook endpoints..."
	@for i in $$(seq 1 90); do \
	  ips=$$($(KUBECTL) -n ingress-nginx get endpointslices -l kubernetes.io/service-name=ingress-nginx-controller-admission -o jsonpath='{.items[*].endpoints[?(@.conditions.ready==true)].addresses[*]}' 2>/dev/null); \
	  [ -n "$$ips" ] && { echo "  admission webhook ready: $$ips"; exit 0; }; \
	  sleep 2; \
	done; \
	echo "!! ingress-nginx admission webhook endpoints never became ready" >&2; exit 1

.PHONY: cert-manager
cert-manager: ## Install cert-manager (required by KubeRocketCI operator webhooks)
	$(KUBECTL) apply -f $(CERT_MANAGER_MANIFEST)
	$(KUBECTL) -n cert-manager rollout status deploy/cert-manager --timeout=300s
	$(KUBECTL) -n cert-manager rollout status deploy/cert-manager-webhook --timeout=300s
	$(KUBECTL) -n cert-manager rollout status deploy/cert-manager-cainjector --timeout=300s

.PHONY: tekton
tekton: ## Install Tekton Pipelines + Triggers + interceptors
	$(KUBECTL) apply -f $(TEKTON_PIPELINE)
	$(KUBECTL) apply -f $(TEKTON_TRIGGERS)
	$(KUBECTL) apply -f $(TEKTON_INTERCEPT)
	$(KUBECTL) -n tekton-pipelines rollout status deploy/tekton-pipelines-controller --timeout=300s
	$(KUBECTL) -n tekton-pipelines rollout status deploy/tekton-triggers-controller --timeout=300s
	# The admission webhook must serve before KubeRocketCI applies its Pipeline CRs; otherwise
	# helm install fails with "connection refused" on webhook.pipeline.tekton.dev.
	$(KUBECTL) -n tekton-pipelines rollout status deploy/tekton-pipelines-webhook --timeout=300s
	$(KUBECTL) -n tekton-pipelines wait --for=condition=Available \
	  deploy/tekton-pipelines-webhook deploy/tekton-triggers-webhook --timeout=300s

.PHONY: argocd
argocd: ## Install Argo CD (chart $(ARGOCD_CHART_VERSION), single instance) + krci AppProject
	helm repo add $(ARGOCD_REPO_NAME) $(ARGOCD_REPO_URL) 2>/dev/null || true
	helm repo update $(ARGOCD_REPO_NAME)
	$(HELM) upgrade --install argocd $(ARGOCD_REPO_NAME)/argo-cd \
	  --version $(ARGOCD_CHART_VERSION) -n $(ARGOCD_NS) --create-namespace \
	  -f values/argo-cd.yaml --wait --timeout 600s
	# The AppProject cannot be expressed in chart values.
	$(KUBECTL) apply -f manifests/argocd-appproject-krci.yaml
	# apps-in-any-namespace: the appset controller needs cluster-wide read on
	# applications/appprojects; the chart does not grant it (edp-cluster-add-ons rbac-hack).
	$(KUBECTL) apply -f manifests/argocd-appset-rbac.yaml
	$(KUBECTL) -n $(ARGOCD_NS) get pods
	@echo "Argo CD UI: http://argocd.$(WILDCARD)   (user admin; password via 'make status')"

.PHONY: argocd-integrate
argocd-integrate: ## (post-krci) Register the GitLab repo creds + create the ci-argocd secret in ns krci
	ARGOCD_NS='$(ARGOCD_NS)' bash scripts/argocd-integrate.sh

# ---- KubeRocketCI -----------------------------------------------------------
.PHONY: repo
repo: ## Add/update the KubeRocketCI helm repo
	helm repo add $(HELM_REPO_NAME) $(HELM_REPO_URL) 2>/dev/null || true
	helm repo update $(HELM_REPO_NAME)

.PHONY: repo-snapshot
repo-snapshot: ## Add/update the KubeRocketCI SNAPSHOT helm repo
	helm repo add $(SNAP_HELM_REPO_NAME) $(SNAP_HELM_REPO_URL) 2>/dev/null || true
	helm repo update $(SNAP_HELM_REPO_NAME)

.PHONY: snapshot-versions
snapshot-versions: repo-snapshot ## Show the latest SNAPSHOT chart versions
	helm search repo $(SNAP_HELM_REPO_NAME) --devel

# One chart from the snapshot repo (`make snapshot-edp-tekton`). Release name = chart name:
# resource names match the umbrella's, so status/e2e/integrate targets work unchanged.
# Latest snapshot unless SNAP_VERSION_<chart> or SNAP_CHART_<chart> is set.
.SECONDEXPANSION:
snapshot-%: $$(if $$(SNAP_CHART_$$*),,repo-snapshot)
	$(HELM) upgrade --install $* $(or $(SNAP_CHART_$*),$(SNAP_HELM_REPO_NAME)/$*) \
	  $(if $(SNAP_CHART_$*),,$(if $(SNAP_VERSION_$*),--version $(SNAP_VERSION_$*),--devel)) \
	  -n $(NS) --create-namespace \
	  -f values/snapshot/global.yaml -f values/snapshot/$*.yaml \
	  $(strip $(addprefix -f ,$(SNAP_OVERLAY)) $(call snap_image_flags,$*)) \
	  --force-conflicts $(SNAP_HELM_ARGS) --wait --timeout 900s

.PHONY: krci-dry-run
krci-dry-run: edp-version $(EDP_REPO_TARGET) ## Render the chart (no install) to reveal required values
	$(HELM) upgrade --install edp $(EDP_CHART_REF) \
	  $(EDP_VERSION_FLAG) -n $(NS) --create-namespace \
	  -f $(VALUES) --dry-run --debug 2>&1 | tail -60

.PHONY: krci
krci: edp-version $(EDP_REPO_TARGET) ## Install KubeRocketCI (edp-install $(EDP_VERSION), or SNAPSHOT=true for per-chart snapshots); renders GitServer/EL + in-cluster Portal (run gitlab-up first)
	# Portal env secret must exist before the chart (envFrom on a missing Secret blocks the pod).
	$(KUBECTL) create namespace $(NS) --dry-run=client -o yaml | $(KUBECTL) apply -f -
	$(KUBECTL) -n $(NS) apply -f manifests/krci-portal-secret.yaml
	# edp-install renders WorkerPool RBAC into krci-agents while the Portal values set
	# AGENT_SUBSTRATE_URL; the namespace must exist.
	$(KUBECTL) create namespace krci-agents --dry-run=client -o yaml | $(KUBECTL) apply -f -
ifeq ($(SNAPSHOT),true)
	# CRD-owning operators first: the umbrella base renders QuickLink CRs and edp-tekton a
	# GitServer CR.
	$(MAKE) $(addprefix snapshot-,$(SNAPSHOT_CRD_CHARTS))
endif
	# --force-conflicts: Helm 4 SSA conflicts with the post-krci kubectl patches on the build
	# tasks and deploy-applicationset-cli; the *-integrate steps re-apply them.
	$(HELM) upgrade --install edp $(EDP_CHART_REF) \
	  $(EDP_VERSION_FLAG) -n $(NS) --create-namespace \
	  -f $(VALUES) --force-conflicts --wait --timeout 900s
ifeq ($(SNAPSHOT),true)
	# Remaining component charts as their own releases.
	$(MAKE) $(addprefix snapshot-,$(SNAPSHOT_CHARTS))
endif
	$(KUBECTL) -n $(NS) get pods

# ---- platform capabilities --------------------------------------------------
.PHONY: prometheus
prometheus: ## Install kube-prometheus-stack ($(PROM_CHART_VERSION)) + Grafana
	helm repo add $(PROM_REPO_NAME) $(PROM_REPO_URL) 2>/dev/null || true
	helm repo update $(PROM_REPO_NAME)
	$(HELM) upgrade --install prometheus $(PROM_REPO_NAME)/kube-prometheus-stack \
	  --version $(PROM_CHART_VERSION) -n $(MONITORING_NS) --create-namespace \
	  -f values/kube-prometheus-stack.yaml --wait --timeout 600s
	$(KUBECTL) -n $(MONITORING_NS) get pods

.PHONY: tekton-results
tekton-results: ## Install Tekton Results (v0.21.0, KRCI manifest) + minimal Postgres
	# Order: Postgres + DB secret (the manifest's results-primary / results-pguser-results
	# contract) before the Results manifest. The api ConfigMap is in the manifest; TLS disabled.
	$(KUBECTL) apply -f manifests/tekton-results-postgres.yaml
	$(KUBECTL) -n $(TEKTON_NS) rollout status deploy/results-primary --timeout=300s
	$(KUBECTL) apply -f $(TEKTON_RESULTS_MANIFEST)
	$(KUBECTL) -n $(TEKTON_NS) rollout status deploy/tekton-results-api --timeout=300s
	$(KUBECTL) -n $(TEKTON_NS) rollout status deploy/tekton-results-watcher --timeout=300s
	# Stable nip.io URL for the Portal's Results reads.
	$(KUBECTL) apply -f manifests/tekton-results-ingress.yaml
	$(KUBECTL) -n $(TEKTON_NS) get pods | grep -E 'results|NAME'
	@echo "Tekton Results API: http://tekton-results.$(WILDCARD)  (set TEKTON_RESULTS_URL to this)"

.PHONY: sonar
sonar: ## Install SonarQube (chart $(SONAR_CHART_VERSION)) + own Postgres + sonar-operator + CRs (always stable, SNAPSHOT-independent)
	# Order: Postgres (the add-ons sonar-primary / sonar-pguser-sonar contract), SonarQube
	# (external jdbc), sonar-operator + its CRs (Sonar/Group/PermissionTemplate/QualityGate/User).
	$(KUBECTL) apply -f manifests/sonar-postgres.yaml
	$(KUBECTL) -n $(SONAR_NS) rollout status deploy/sonar-primary --timeout=300s
	# Admin secret before the chart: the post-install hook reads it to set the admin password
	# on first startup; the sonar-operator authenticates with the same secret.
	$(KUBECTL) apply -f manifests/sonar-admin-secret.yaml
	helm repo add $(SONAR_REPO_NAME) $(SONAR_REPO_URL) 2>/dev/null || true
	helm repo update $(SONAR_REPO_NAME)
	$(HELM) upgrade --install sonar $(SONAR_REPO_NAME)/sonarqube \
	  --version $(SONAR_CHART_VERSION) -n $(SONAR_NS) --create-namespace \
	  -f values/sonarqube.yaml --wait --timeout 900s
	helm repo add $(STABLE_HELM_REPO_NAME) $(STABLE_HELM_REPO_URL) 2>/dev/null || true
	helm repo update $(STABLE_HELM_REPO_NAME)
	$(HELM) upgrade --install sonar-operator $(STABLE_HELM_REPO_NAME)/sonar-operator \
	  --version $(SONAR_OPERATOR_VERSION) -n $(SONAR_NS) --wait --timeout 300s
	$(KUBECTL) apply -f manifests/sonar-operator-crs.yaml
	$(KUBECTL) -n $(SONAR_NS) get pods
	@echo "SonarQube UI: https://sonar.$(WILDCARD)  (user admin; password via 'make status')"

.PHONY: sonar-integrate
sonar-integrate: ## (post-krci) Mint a token + create the ci-sonarqube secret in ns krci
	bash scripts/sonar-integrate.sh

.PHONY: deptrack
deptrack: ## Install Dependency-Track (chart $(DEPTRACK_CHART_VERSION)) + own Postgres (KRCI SCA backend; optional, not part of `make testbed`)
	# Order: Postgres (the add-ons deptrack-primary / deptrack-pguser-deptrack contract),
	# then Dependency-Track (external jdbc).
	$(KUBECTL) apply -f manifests/deptrack-postgres.yaml
	$(KUBECTL) -n $(DEPTRACK_NS) rollout status deploy/deptrack-primary --timeout=300s
	helm repo add $(DEPTRACK_REPO_NAME) $(DEPTRACK_REPO_URL) 2>/dev/null || true
	helm repo update $(DEPTRACK_REPO_NAME)
	$(HELM) upgrade --install deptrack $(DEPTRACK_REPO_NAME)/dependency-track \
	  --version $(DEPTRACK_CHART_VERSION) -n $(DEPTRACK_NS) \
	  -f values/dependency-track.yaml --wait --timeout 900s
	$(KUBECTL) -n $(DEPTRACK_NS) get pods
	@echo "Dependency-Track UI: https://deptrack.$(WILDCARD)  (run 'make deptrack-integrate' next)"

.PHONY: deptrack-integrate
deptrack-integrate: ## (post-krci, optional) Set the admin password, mint API keys, wire ci-dependency-track + the Portal API key, enable OSV
	bash scripts/deptrack-integrate.sh

.PHONY: defectdojo
defectdojo: ## Install DefectDojo (chart $(DEFECTDOJO_CHART_VERSION), bundled PostgreSQL + Valkey; KRCI findings store) + Trivy Operator (chart $(TRIVY_OPERATOR_CHART_VERSION), ns $(TRIVY_OPERATOR_NS)); optional, not part of `make testbed`
	# DB, broker and secrets come from the chart. First start runs the initializer Job (migrations, 3-6 min).
	helm repo add $(DEFECTDOJO_REPO_NAME) $(DEFECTDOJO_REPO_URL) 2>/dev/null || true
	helm repo update $(DEFECTDOJO_REPO_NAME)
	$(HELM) upgrade --install defectdojo $(DEFECTDOJO_REPO_NAME)/defectdojo \
	  --version $(DEFECTDOJO_CHART_VERSION) -n $(DEFECTDOJO_NS) --create-namespace \
	  -f values/defectdojo.yaml --wait --timeout 900s
	$(KUBECTL) -n $(DEFECTDOJO_NS) rollout status deploy/defectdojo-django --timeout=300s
	# Built-in Trivy server downloads the vulnerability DB on first start (~1 min).
	helm repo add $(TRIVY_OPERATOR_REPO_NAME) $(TRIVY_OPERATOR_REPO_URL) 2>/dev/null || true
	helm repo update $(TRIVY_OPERATOR_REPO_NAME)
	$(HELM) upgrade --install trivy-operator $(TRIVY_OPERATOR_REPO_NAME)/trivy-operator \
	  --version $(TRIVY_OPERATOR_CHART_VERSION) -n $(TRIVY_OPERATOR_NS) --create-namespace \
	  -f values/trivy-operator.yaml --wait --timeout 600s
	$(KUBECTL) -n $(DEFECTDOJO_NS) get pods
	$(KUBECTL) -n $(TRIVY_OPERATOR_NS) get pods
	@echo "DefectDojo UI: http://defectdojo.$(WILDCARD)  (run 'make defectdojo-integrate' next)"

.PHONY: defectdojo-integrate
defectdojo-integrate: repo ## (optional; re-run after make krci) Mint the admin API token; wire ci-defectdojo (ns krci), the Portal DEFECTDOJO_TOKEN, defectdojo-credentials (ns krci-security, kept when present) + install krci-security-operator $(SECURITY_OPERATOR_VERSION)
	CTX='$(CTX)' NS='$(NS)' DEFECTDOJO_NS='$(DEFECTDOJO_NS)' SECURITY_NS='$(DEFECTDOJO_SECURITY_NS)' \
	  DEFECTDOJO_CLUSTER_NAME='$(DEFECTDOJO_CLUSTER_NAME)' WILDCARD='$(WILDCARD)' TRIVY_NS='$(TRIVY_OPERATOR_NS)' \
	  SECURITY_OPERATOR_VERSION='$(SECURITY_OPERATOR_VERSION)' SECURITY_OPERATOR_REPO='$(HELM_REPO_NAME)' \
	  SECURITY_OPERATOR_CHART='$(SECURITY_OPERATOR_CHART)' SECURITY_OPERATOR_IMAGE='$(SECURITY_OPERATOR_IMAGE)' \
	  bash scripts/defectdojo-integrate.sh

.PHONY: defectdojo-down
defectdojo-down: ## Uninstall krci-security-operator + DefectDojo + Trivy Operator, delete ns $(DEFECTDOJO_SECURITY_NS), $(DEFECTDOJO_NS) (database, secrets), $(TRIVY_OPERATOR_NS), the Trivy CRDs (all reports) + the integration credentials
	CTX='$(CTX)' NS='$(NS)' DEFECTDOJO_NS='$(DEFECTDOJO_NS)' SECURITY_NS='$(DEFECTDOJO_SECURITY_NS)' \
	  WILDCARD='$(WILDCARD)' bash scripts/defectdojo-integrate.sh --remove
	$(HELM) uninstall trivy-operator -n $(TRIVY_OPERATOR_NS) --ignore-not-found --wait --timeout 300s
	# helm uninstall keeps chart CRDs; deleting them deletes every report CR.
	$(KUBECTL) get crd -o name | grep '\.aquasecurity\.github\.io$$' | xargs -r $(KUBECTL) delete --wait --timeout=300s
	$(KUBECTL) delete namespace $(TRIVY_OPERATOR_NS) --ignore-not-found --wait --timeout=300s
	$(HELM) uninstall defectdojo -n $(DEFECTDOJO_NS) --ignore-not-found --wait --timeout 300s
	$(KUBECTL) delete namespace $(DEFECTDOJO_NS) --ignore-not-found --wait --timeout=300s

# ---- Substrate (optional) ----------------------------------------------------
.PHONY: substrate
substrate: ## (optional) Install Agent Substrate $(SUBSTRATE_VERSION) from release images (values/substrate-install.yaml) + kubectl-ate; re-run after a Docker restart
	SUBSTRATE_VERSION='$(SUBSTRATE_VERSION)' CLUSTER='$(CLUSTER)' bash scripts/substrate.sh

.PHONY: substrate-integrate
substrate-integrate: repo-snapshot ## (post-krci, optional; re-run after make substrate) Landing zone krci-agents: egress gateway trusts SUBSTRATE_EGRESS_CA, namespace + atespace + WorkerPool + namespace policy, GitLab user krci-agent (secret krci-agents/gitlab), krci-agent-dispatcher $(AGENT_DISPATCHER_VERSION)
	SUBSTRATE_VERSION='$(SUBSTRATE_VERSION)' SUBSTRATE_EGRESS_CA='$(SUBSTRATE_EGRESS_CA)' \
	  AGENT_DISPATCHER_VERSION='$(AGENT_DISPATCHER_VERSION)' AGENT_DISPATCHER_REPO='$(SNAP_HELM_REPO_NAME)' \
	  AGENT_DISPATCHER_CHART='$(AGENT_DISPATCHER_CHART)' AGENT_DISPATCHER_IMAGE='$(AGENT_DISPATCHER_IMAGE)' \
	  WILDCARD='$(WILDCARD)' bash scripts/substrate-integrate.sh

.PHONY: substrate-portal
substrate-portal: ## (post-krci, optional; after substrate-integrate, re-run after make substrate) Portal Agent mode: ns $(NS) label ate.dev/api-access=true + global viewer for the Portal ServiceAccount; AGENT_SUBSTRATE_URL from the Portal values
	CTX='$(CTX)' NS='$(NS)' SUBSTRATE_VERSION='$(SUBSTRATE_VERSION)' bash scripts/substrate-portal.sh

.PHONY: substrate-hook
substrate-hook: ## (post-e2e, optional; after substrate-integrate) krci-agent-dispatcher hook on test-go-app (issue and note events, SSL verification on) + protected branch agent/* (push Developers, merge Maintainers, no force push); test delivery
	bash scripts/substrate-hook.sh

.PHONY: agent-e2e
agent-e2e: ## (after substrate-hook) Issue agent on test-go-app: issue → turn 1 → merge request merged → done
	SUBSTRATE_VERSION='$(SUBSTRATE_VERSION)' bash scripts/agent-e2e.sh

# ---- access -----------------------------------------------------------------
.PHONY: token
token: ## Mint a 24h cluster-admin token for Portal login (local only)
	@$(KUBECTL) -n $(NS) get sa krci-admin >/dev/null 2>&1 || $(KUBECTL) -n $(NS) create sa krci-admin
	$(KUBECTL) get clusterrolebinding krci-admin >/dev/null 2>&1 || \
	  $(KUBECTL) create clusterrolebinding krci-admin --clusterrole=cluster-admin --serviceaccount=$(NS):krci-admin
	@echo "----- BEARER TOKEN (paste into the Portal 'Sign In with Token' dialog) -----"
	@$(KUBECTL) -n $(NS) create token krci-admin --duration=24h

.PHONY: status
status: ## Show cluster + KubeRocketCI status (tool URLs grouped at the bottom)
	@$(KUBECTL) get nodes
	@echo "--- metrics-server ---"; $(KUBECTL) get apiservice v1beta1.metrics.k8s.io -o jsonpath='{.status.conditions[?(@.type=="Available")].status}' 2>/dev/null | grep -qx True && $(KUBECTL) top nodes || echo "(metrics.k8s.io not available — run make metrics-server)"
	@echo "--- krci pods ---"; $(KUBECTL) -n $(NS) get pods
	@echo "--- ingresses ---"; $(KUBECTL) -n $(NS) get ingress
	@echo "--- monitoring ---"; $(KUBECTL) -n $(MONITORING_NS) get pods 2>/dev/null || echo "(not installed)"
	@echo "--- argocd ---"; $(KUBECTL) -n $(ARGOCD_NS) get pods 2>/dev/null || echo "(not installed)"
	@echo "--- sonar ---"; $(KUBECTL) -n $(SONAR_NS) get pods 2>/dev/null || echo "(not installed)"
	@$(KUBECTL) -n $(NS) get secret ci-sonarqube >/dev/null 2>&1 && echo "    KRCI integration: secret/ci-sonarqube present (ns $(NS))" || echo "    KRCI integration: ci-sonarqube MISSING (run make sonar-integrate)"
	@echo "--- dependency-track ---"; $(KUBECTL) get ns $(DEPTRACK_NS) >/dev/null 2>&1 && $(KUBECTL) -n $(DEPTRACK_NS) get pods || echo "(not installed; optional: make deptrack)"
	@$(KUBECTL) get ns $(DEPTRACK_NS) >/dev/null 2>&1 && { $(KUBECTL) -n $(NS) get secret ci-dependency-track >/dev/null 2>&1 && echo "    KRCI integration: secret/ci-dependency-track present (ns $(NS))" || echo "    KRCI integration: ci-dependency-track MISSING (run make deptrack-integrate)"; } || true
	@echo "--- defectdojo ---"; $(KUBECTL) get ns $(DEFECTDOJO_NS) >/dev/null 2>&1 && $(KUBECTL) -n $(DEFECTDOJO_NS) get pods || echo "(not installed; optional: make defectdojo)"
	@$(KUBECTL) get ns $(DEFECTDOJO_NS) >/dev/null 2>&1 && { $(KUBECTL) -n $(NS) get secret ci-defectdojo >/dev/null 2>&1 && echo "    KRCI integration: secret/ci-defectdojo present (ns $(NS))" || echo "    KRCI integration: ci-defectdojo MISSING (run make defectdojo-integrate)"; } || true
	@$(KUBECTL) get ns $(DEFECTDOJO_NS) >/dev/null 2>&1 && { $(KUBECTL) -n $(DEFECTDOJO_SECURITY_NS) get secret defectdojo-credentials >/dev/null 2>&1 && echo "    Operator: secret/defectdojo-credentials present (ns $(DEFECTDOJO_SECURITY_NS))" || echo "    Operator: defectdojo-credentials MISSING (run make defectdojo-integrate)"; } || true
	@$(KUBECTL) get ns $(DEFECTDOJO_NS) >/dev/null 2>&1 && { $(KUBECTL) -n $(DEFECTDOJO_SECURITY_NS) get deploy krci-security-operator >/dev/null 2>&1 && echo "    Operator: deploy/krci-security-operator $$($(KUBECTL) -n $(DEFECTDOJO_SECURITY_NS) get deploy krci-security-operator -o jsonpath='{.status.readyReplicas}/{.spec.replicas} ready, image {.spec.template.spec.containers[0].image}')" || echo "    Operator: krci-security-operator NOT INSTALLED (run make defectdojo-integrate)"; } || true
	@echo "--- trivy-operator ---"; $(KUBECTL) get ns $(TRIVY_OPERATOR_NS) >/dev/null 2>&1 && { $(KUBECTL) -n $(TRIVY_OPERATOR_NS) get pods; echo "    VulnerabilityReports: $$($(KUBECTL) get vulnerabilityreports -A --no-headers 2>/dev/null | wc -l | tr -d ' ')"; } || echo "(not installed; optional: make defectdojo)"
	@echo "--- gitlab ---"; $(KUBECTL) -n gitlab get pods 2>/dev/null | grep -E 'gitlab|NAME' || echo "(not installed)"
	@echo "--- tekton-results ---"; $(KUBECTL) -n $(TEKTON_NS) get pods 2>/dev/null | grep -E 'results' || echo "(not installed)"
	@echo ""
	@echo "================ Tool URLs & credentials (local only) ================"
	@$(KUBECTL) -n $(ARGOCD_NS) get ingress argocd-server >/dev/null 2>&1 && { echo -n "  Argo CD UI:     http://argocd.$(WILDCARD)  (user admin / "; $(KUBECTL) -n $(ARGOCD_NS) get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d; echo ")"; } || true
	@$(KUBECTL) -n $(SONAR_NS) get ingress sonar >/dev/null 2>&1 && { echo -n "  SonarQube UI:   https://sonar.$(WILDCARD)  (user admin / "; $(KUBECTL) -n $(SONAR_NS) get secret sonar-admin-password -o jsonpath='{.data.password}' | base64 -d; echo ")"; } || true
	@$(KUBECTL) -n $(DEPTRACK_NS) get secret deptrack-admin-password >/dev/null 2>&1 && { echo -n "  Dep-Track UI:   https://deptrack.$(WILDCARD)  (user admin / "; $(KUBECTL) -n $(DEPTRACK_NS) get secret deptrack-admin-password -o jsonpath='{.data.password}' | base64 -d; echo ")"; } || true
	@$(KUBECTL) -n $(DEFECTDOJO_NS) get secret defectdojo >/dev/null 2>&1 && { echo -n "  DefectDojo UI:  http://defectdojo.$(WILDCARD)  (user admin / "; $(KUBECTL) -n $(DEFECTDOJO_NS) get secret defectdojo -o jsonpath='{.data.DD_ADMIN_PASSWORD}' | base64 -d; echo ")"; } || true
	@$(KUBECTL) -n gitlab get secret gitlab-root-password >/dev/null 2>&1 && { echo -n "  GitLab UI:      https://gitlab.$(WILDCARD)  (user root / "; $(KUBECTL) -n gitlab get secret gitlab-root-password -o jsonpath='{.data.password}' | base64 -d; echo ")"; } || true
	@$(KUBECTL) -n $(TEKTON_NS) get ingress tekton-results-api >/dev/null 2>&1 && echo "  Results API:    http://tekton-results.$(WILDCARD)" || true
	@$(KUBECTL) -n $(MONITORING_NS) get ingress prometheus-grafana >/dev/null 2>&1 && { echo -n "  Grafana UI:     http://grafana.$(WILDCARD)  (user admin / "; $(KUBECTL) -n $(MONITORING_NS) get secret prometheus-grafana -o jsonpath='{.data.admin-password}' | base64 -d; echo ")"; } || true
	@$(KUBECTL) -n $(NS) get ingress krci-portal >/dev/null 2>&1 && echo "  Portal UI:      https://portal.$(WILDCARD)  (HTTPS/self-signed; sign in with the ServiceAccount token from 'make token')" || true
	@echo ""
	@echo "--- portal .env values ---"
	@$(KUBECTL) -n $(TEKTON_NS) get ingress tekton-results-api >/dev/null 2>&1 && echo "    TEKTON_RESULTS_URL=http://tekton-results.$(WILDCARD)" || true
	@$(KUBECTL) -n $(NS) get ingress gitfusion >/dev/null 2>&1 && echo "    GITFUSION_URL=http://gitfusion.$(WILDCARD)" || echo "    GITFUSION_URL=(gitfusion ingress not found — run make krci)"
	@$(KUBECTL) -n $(MONITORING_NS) get ingress prometheus-kube-prometheus-prometheus >/dev/null 2>&1 && echo "    PROMETHEUS_URL=http://prometheus.$(WILDCARD)" || echo "    PROMETHEUS_URL=(prometheus ingress not found — run make prometheus)"
	@$(KUBECTL) -n $(SONAR_NS) get ingress sonar >/dev/null 2>&1 && echo "    SONAR_HOST_URL=https://sonar.$(WILDCARD)" || echo "    SONAR_HOST_URL=(sonar ingress not found — run make sonar)"
	@$(KUBECTL) -n $(NS) get secret ci-sonarqube >/dev/null 2>&1 && { echo -n "    SONAR_TOKEN="; $(KUBECTL) -n $(NS) get secret ci-sonarqube -o jsonpath='{.data.token}' | base64 -d; echo; } || echo "    SONAR_TOKEN=(ci-sonarqube secret not found — run make sonar-integrate)"
	@$(KUBECTL) get ns $(DEPTRACK_NS) >/dev/null 2>&1 && { $(KUBECTL) -n $(DEPTRACK_NS) get ingress deptrack >/dev/null 2>&1 && echo "    DEPENDENCY_TRACK_URL=https://deptrack.$(WILDCARD)" || echo "    DEPENDENCY_TRACK_URL=(deptrack ingress not found — run make deptrack)"; } || true
	@$(KUBECTL) get ns $(DEPTRACK_NS) >/dev/null 2>&1 && { key=$$($(KUBECTL) -n $(NS) get secret krci-portal-secret -o jsonpath='{.data.DEPENDENCY_TRACK_API_KEY}' 2>/dev/null | base64 -d); [ -n "$$key" ] && echo "    DEPENDENCY_TRACK_API_KEY=$$key" || echo "    DEPENDENCY_TRACK_API_KEY=(not set in krci-portal-secret — run make deptrack-integrate)"; } || true
	@$(KUBECTL) get ns $(DEFECTDOJO_NS) >/dev/null 2>&1 && { $(KUBECTL) -n $(DEFECTDOJO_NS) get ingress defectdojo >/dev/null 2>&1 && { echo "    DEFECTDOJO_URL=http://defectdojo.$(WILDCARD)"; echo "    DEFECTDOJO_WEB_URL=http://defectdojo.$(WILDCARD)"; } || echo "    DEFECTDOJO_URL=(defectdojo ingress not found — run make defectdojo)"; } || true
	@$(KUBECTL) get ns $(DEFECTDOJO_NS) >/dev/null 2>&1 && { key=$$($(KUBECTL) -n $(DEFECTDOJO_SECURITY_NS) get secret defectdojo-credentials -o jsonpath='{.data.token}' 2>/dev/null | base64 -d); [ -n "$$key" ] && echo "    DEFECTDOJO_TOKEN=$$key" || echo "    DEFECTDOJO_TOKEN=(defectdojo-credentials not found — run make defectdojo-integrate)"; } || true

# ---- self-hosted git --------------------------------------------------------
# GitLab is a platform dependency. gitlab-up runs before krci: the chart renders the
# GitServer/EventListener from edp-tekton.gitServers and connects with the ci-gitlab secret.
# gitlab-integrate runs after krci: build task patches, GitOps repo. `make testbed`
# chains them in order.
.PHONY: preload
preload: ## Load the GitLab image from the host docker cache into kind (skips the ~3GB pull)
	@for img in $(PRELOAD_IMAGES); do \
	  docker image inspect "$$img" >/dev/null 2>&1 || docker pull "$$img"; \
	  if docker exec $(CLUSTER)-control-plane ctr -n k8s.io images ls -q 2>/dev/null | grep -qF "$$img"; then \
	    echo "  $$img already in the kind node"; \
	  else \
	    kind load docker-image "$$img" --name $(CLUSTER); \
	  fi; \
	done

.PHONY: gitlab-up
gitlab-up: preload ## (pre-krci) Deploy GitLab + bootstrap creds/secrets + CoreDNS
	GITLAB_ROOT_PASSWORD='$(GITLAB_ROOT_PASSWORD)' bash scripts/gitlab-up.sh

.PHONY: gitlab-users
gitlab-users: ## (pre-krci) Onboard the KRCI GitLab users: Administrator profile, krci-ci (secret ci-gitlab); rotates tokens
	bash scripts/gitlab-users.sh

.PHONY: gitlab-integrate
gitlab-integrate: ## (post-krci) Package registry in the build tasks + GitOps repo
	bash scripts/gitlab-integrate.sh

.PHONY: e2e
e2e: ## Validate end-to-end: MR -> review -> merge -> build -> deploy (demo/dev); PASS = all green + app deployed
	bash scripts/e2e.sh

.PHONY: e2e-java
e2e-java: ## Validate Java/Maven -> GitLab Package Registry: onboard -> MR -> review -> merge -> build (registry tasks green; docker image build is a known arm64 base-image issue)
	bash scripts/e2e-java.sh

# ---- GitLab CI (alternative CI engine to Tekton) ----------------------------
# A Codebase with spec.ciTool=gitlab runs its CI in GitLab CI: the operator injects
# .gitlab-ci.yml and skips the Tekton EventListener. `make gitlab-ci` installs the runner
# and onboards the app; `make e2e-gitlabci` validates.
.PHONY: gitlab-ci
gitlab-ci: ## (GitLab CI) Set up CI in GitLab CI instead of Tekton: install the runner + onboard the Java app
	GITLAB_RUNNER_CHART_VERSION='$(GITLAB_RUNNER_CHART_VERSION)' bash scripts/gitlab-runner.sh
	bash scripts/gitlab-ci-onboard.sh

.PHONY: e2e-gitlabci
e2e-gitlabci: ## (GitLab CI) Validate GitLab CI instead of Tekton: MR -> review pipeline green -> merge -> build pipeline green
	bash scripts/e2e-gitlabci.sh

.PHONY: gitlab-status
gitlab-status: ## Show GitLab + GitServer + EventListener + webhook state
	@echo "--- gitlab pod ---";    $(KUBECTL) -n gitlab get pods 2>/dev/null || echo "(not installed)"
	@$(KUBECTL) -n gitlab get secret gitlab-root-password >/dev/null 2>&1 && { echo -n "    GitLab UI: https://gitlab.$(WILDCARD)  (user root / "; $(KUBECTL) -n gitlab get secret gitlab-root-password -o jsonpath='{.data.password}' | base64 -d; echo " — local only)"; } || true
	@echo "--- gitserver ---";     $(KUBECTL) -n $(NS) get gitserver gitlab -o jsonpath='{.status}' 2>/dev/null; echo
	@echo "--- eventlistener ---"; $(KUBECTL) -n $(NS) get eventlistener edp-gitlab 2>/dev/null || echo "(none yet)"
	@echo "--- el ingress ---";    $(KUBECTL) -n $(NS) get ingress event-listener-gitlab 2>/dev/null || echo "(none yet)"
	@echo "--- coredns rewrites ---"; $(KUBECTL) -n kube-system get cm coredns -o jsonpath='{.data.Corefile}' | grep 'rewrite name' || true
	@echo "--- pipelineruns ---";  $(KUBECTL) -n $(NS) get pipelinerun 2>/dev/null | tail -8 || echo "(none)"
	@echo "--- gitlab runner (GitLab CI path) ---"; $(KUBECTL) -n gitlab-runner get pods 2>/dev/null | grep -E 'gitlab-runner|NAME' || echo "(not installed — run make gitlab-ci)"
	@echo "--- gitlab-ci codebase ---"; $(KUBECTL) -n $(NS) get codebase java-gitlabci-app 2>/dev/null || echo "(none — run make gitlab-ci)"

# ---- Envoy Gateway (Gateway API traffic engine) -----------------------------
# Gateway-API counterpart of `make ingress`: controller, CRDs, the 'eg' GatewayClass and the
# PodMonitor for Envoy proxy metrics. Applications own their Gateway/HTTPRoute objects.
# Opt-in: not part of `make up`/`testbed`.
.PHONY: envoy
envoy: ## Install Envoy Gateway (Gateway API + Envoy CRDs + controller + 'eg' GatewayClass) + proxy metrics PodMonitor
	$(HELM) upgrade --install eg oci://docker.io/envoyproxy/gateway-helm \
	  --version $(ENVOY_GATEWAY_VERSION) -n $(ENVOY_GATEWAY_NS) --create-namespace \
	  --wait --timeout 300s
	$(KUBECTL) -n $(ENVOY_GATEWAY_NS) rollout status deploy/envoy-gateway --timeout=300s
	$(KUBECTL) apply -f manifests/envoy-gatewayclass.yaml
	$(KUBECTL) wait --for=condition=Accepted gatewayclass/eg --timeout=120s
	$(KUBECTL) apply -f manifests/envoy-metrics-podmonitor.yaml

# ---- Gerrit (optional) -------------------------------------------------------
.PHONY: gerrit-up
gerrit-up: ## (post-krci, optional) Gerrit $(GERRIT_OPERATOR_VERSION) over HTTPS in ns krci: certificate, DNS, CA bundle, GitServer, Argo CD repo-creds
	CTX='$(CTX)' ARGOCD_NS='$(ARGOCD_NS)' GERRIT_OPERATOR_VERSION='$(GERRIT_OPERATOR_VERSION)' \
	  GERRIT_OPERATOR_CHART='$(GERRIT_OPERATOR_CHART)' GERRIT_OPERATOR_IMAGE='$(GERRIT_OPERATOR_IMAGE)' \
	  bash scripts/gerrit-up.sh

.PHONY: gerrit-check
gerrit-check: ## (after gerrit-up) No SSH in Gerrit + Git over HTTPS from an operator pod and a TaskRun + Argo CD repository connection
	CTX='$(CTX)' ARGOCD_NS='$(ARGOCD_NS)' bash scripts/gerrit-check.sh

# --take-ownership: gerrit-up makes the GitServer, EventListener and Ingress outside Helm.
.PHONY: gerrit-pipelines
gerrit-pipelines: ## (after gerrit-up, snapshot testbed) edp-tekton with the Gerrit pipelines; pass the SNAP_OVERLAY of the cluster
	@$(HELM) status edp-tekton -n $(NS) >/dev/null || { echo "!! gerrit-pipelines needs a SNAPSHOT=true testbed" >&2; exit 1; }
	$(MAKE) snapshot-edp-tekton SNAP_HELM_ARGS=--take-ownership \
	  SNAP_OVERLAY='$(SNAP_OVERLAY) values/snapshot/local-gerrit.yaml'
	$(MAKE) gitlab-integrate
	$(MAKE) argocd-integrate

# ---- lifecycle --------------------------------------------------------------
.PHONY: up
up: preflight cluster metrics-server ingress cert-manager tekton argocd ## Platform prerequisites (cluster + metrics-server + ingress + cert-manager + Tekton + Argo CD; no KRCI yet)
	@echo "Prerequisites up. Next: SNAPSHOT=true make testbed (adds deps + GitLab, then installs KRCI last)."

# Dependencies first, KRCI last (its values reference them), then the post-install glue:
#   up (cluster -> metrics-server -> ingress -> cert-manager -> tekton -> argocd) -> prometheus -> tekton-results -> sonar -> gitlab-up -> krci -> gitlab-integrate -> argocd-integrate -> sonar-integrate
.PHONY: testbed
testbed: edp-version up prometheus tekton-results sonar gitlab-up krci gitlab-integrate argocd-integrate sonar-integrate ## Full platform: deps first, KRCI (with gitServers/registry values) last
	@echo "Full platform up. KRCI installed last; GitServer/EventListener rendered from values. Validate: make e2e"

.PHONY: down
down: ## Delete the kind cluster
	kind delete cluster --name $(CLUSTER)

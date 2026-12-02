# Check https://github.com/fluxcd/flux2/blob/main/.github/runners/prereq.sh if
# you're updating kustomize versions.
KUSTOMIZE := ./bin/kustomize
KUSTOMIZE_VERSION ?= v5.6.0

HELM := ./bin/helm

YQ := ./bin/yq
YQ_VERSION := 4.31.2

# Needs `devctl reservation check-extras` (v8.168.0+) with its bundle checks
# (v8.176.0+); v8.177.6 also knows the force upgrade blocks that reserve writes.
DEVCTL := ./bin/devctl
DEVCTL_VERSION ?= v8.177.6

GNU_SED := $(shell sed --version 1>/dev/null 2>&1; echo $$?)
OS ?= $(shell go env GOOS 2>/dev/null || echo linux)
ARCH ?= $(shell go env GOARCH 2>/dev/null || echo amd64)

BUILD_CATALOG_TARGETS := $(addsuffix -catalogs, $(addprefix build-,$(notdir $(wildcard management-clusters/*))))
BUILD_COLLECTIONS_TARGETS := $(addsuffix -collections, $(addprefix build-,$(notdir $(wildcard management-clusters/*))))
BUILD_MC_TARGETS := $(addprefix build-,$(notdir $(wildcard management-clusters/*)))

BUILD_CRD_TARGETS := build-common-crds build-common-flux-v2-crds build-flux-app-crds build-flux-app-v2-crds build-flux-operator-crds build-giantswarm-crds

BUILD_FLUX_APP_TARGETS := build-flux-app-customer build-flux-app-giantswarm

BASE_REPOSITORY := giantswarm/management-cluster-bases
MCB_BRANCH ?= main

# What `build-changed-collections` compares the working tree against. CI passes
# the pull request's base commit; the default suits a laptop.
DIFF_BASE ?= origin/main

# TODO Change https://github.com/giantswarm/apptestctl/blame/90942be9c1c2fd58f765bc191d8ef5889717eb4b/hack/sync-crds.sh to use these instead (ATS will need make too tho)
.PHONY: build-catalogs-with-defaults
build-catalogs-with-defaults: $(KUSTOMIZE) ## Build Giant Swarm catalogs with default configuration
	@echo "====> $@"
	mkdir -p output
	$(KUSTOMIZE) build --load-restrictor LoadRestrictionsNone https://github.com/${BASE_REPOSITORY}//bases/catalogs?ref=${MCB_BRANCH} -o output/catalogs-with-defaults.yaml

.PHONY: $(BUILD_CATALOG_TARGETS)
$(BUILD_CATALOG_TARGETS): $(KUSTOMIZE) ## Build Giant Swarm catalogs for management clusters
	@echo "====> $@"
	mkdir -p output
	$(KUSTOMIZE) build --load-restrictor LoadRestrictionsNone management-clusters/$(subst build-,,$(subst -catalogs,,$@))/catalogs -o output/$(subst build-,,$(subst -catalogs,,$@))-catalogs.yaml

.PHONY: $(BUILD_COLLECTIONS_TARGETS)
$(BUILD_COLLECTIONS_TARGETS): $(KUSTOMIZE) ## Build the collections overlay of a management cluster
	@echo "====> $@"
	mkdir -p output
	$(KUSTOMIZE) build --load-restrictor LoadRestrictionsNone management-clusters/$(subst build-,,$(subst -collections,,$@))/collections -o output/$(subst build-,,$(subst -collections,,$@))-collections.yaml

# Renders only what changed, so a pull request pays for the clusters it touches
# instead of the whole fleet. Every cluster is attempted, so one broken overlay
# does not hide the next one.
#
# A changed extras or collections overlay gets `devctl reservation check-extras`: reservation
# blocks must stay the last patches, as a patch after one can move the reserved
# source off its dev build. On a bundle HelmRelease, the reservation post-renderers
# must also stay the last entries of spec.postRenderers. devctl checks this only
# when it writes a block, so a hand edit would otherwise go unnoticed until the
# next reservation command.
.PHONY: build-changed-collections
build-changed-collections: ## Build the collections overlay, and check the reservation blocks of the collections and extras, of every management cluster changed since DIFF_BASE
	@echo "====> $@"
	@changed=$$({ git diff --no-renames --name-only $(DIFF_BASE) -- management-clusters; \
		git ls-files --others --exclude-standard -- management-clusters; }); \
	mcs=$$(echo "$$changed" | sed -n 's|^management-clusters/\([^/]*\)/collections/.*|\1|p' | sort -u); \
	extras=$$(echo "$$changed" | sed -n 's|^management-clusters/\([^/]*\)/extras/.*|\1|p' | sort -u); \
	if [ -z "$$mcs$$extras" ]; then \
		echo "no management cluster collections or extras changed since $(DIFF_BASE)"; \
		exit 0; \
	fi; \
	rc=0; \
	$(MAKE) $(DEVCTL) || exit 1; \
	for mc in $$mcs; do \
		if [ ! -d "management-clusters/$$mc/collections" ]; then \
			echo "skip  $$mc (collections removed)"; \
		elif $(MAKE) build-$$mc-collections; then \
			echo "ok    $$mc"; \
			DEVCTL_UNSAFE_FORCE_VERSION=$(DEVCTL_VERSION:v%=%) $(DEVCTL) reservation check-extras management-clusters/$$mc/collections/kustomization.yaml \
				&& echo "ok    $$mc collections reservations" || { echo "FAIL  $$mc collections reservations"; rc=1; }; \
		else \
			echo "FAIL  $$mc"; \
			rc=1; \
		fi; \
	done; \
	for mc in $$extras; do \
		if [ ! -f "management-clusters/$$mc/extras/kustomization.yaml" ]; then \
			echo "skip  $$mc extras (removed)"; \
		elif DEVCTL_UNSAFE_FORCE_VERSION=$(DEVCTL_VERSION:v%=%) $(DEVCTL) reservation check-extras management-clusters/$$mc/extras/kustomization.yaml; then \
			echo "ok    $$mc extras"; \
		else \
			echo "FAIL  $$mc extras"; \
			rc=1; \
		fi; \
	done; \
	exit $$rc

.PHONY: $(BUILD_CRD_TARGETS)
build-common-flux-v2-crds:  ## Builds https://github.com/giantswarm/management-cluster-bases//bases/crds/common-flux-v2
build-flux-app-v2-crds:  ## Builds https://github.com/giantswarm/management-cluster-bases//bases/crds/flux-app-v2
build-flux-operator-crds:  ## Builds https://github.com/giantswarm/management-cluster-bases//bases/crds/flux-operator
build-giantswarm-crds:  ## Builds https://github.com/giantswarm/management-cluster-bases//bases/crds/giantswarm
$(BUILD_CRD_TARGETS): $(KUSTOMIZE) ## Build CRDs
	@echo "====> $@"

	rm -rf /tmp/mcb.${MCB_BRANCH}
	git clone -b $(MCB_BRANCH) https://github.com/${BASE_REPOSITORY} /tmp/mcb.${MCB_BRANCH}

	mkdir -p output

	$(KUSTOMIZE) build --load-restrictor LoadRestrictionsNone /tmp/mcb.${MCB_BRANCH}/bases/crds/$(subst build-,,$(subst -crds,,$@)) -o output/$(subst build-,,$(subst -crds,,$@))-crds.yaml

.PHONY: $(BUILD_FLUX_APP_TARGETS)
build-flux-app-giantswarm: ## Can take FLUX_MAJOR_VERSION=1|2|... DISABLE_FLUX_KSM=1 DISABLE_VPA=1.
$(BUILD_FLUX_APP_TARGETS): TMP_BASE = bases/flux-app-tmp-giantswarm
$(BUILD_FLUX_APP_TARGETS): $(KUSTOMIZE) $(HELM) $(YQ)
	@echo "====> $@"

	rm -rf /tmp/mcb.${MCB_BRANCH}
	git clone -b $(MCB_BRANCH) https://github.com/${BASE_REPOSITORY} /tmp/mcb.${MCB_BRANCH}

	mkdir -p output

	rm -rf $(TMP_BASE)

	cp -a /tmp/mcb.${MCB_BRANCH}/bases/flux-app-v${FLUX_MAJOR_VERSION} $(TMP_BASE)
ifeq ($(DISABLE_FLUX_KSM),1)
	@# This makes sense only for build-flux-app-cluster, but makes no harm to other targets
	$(YQ) e -i '(.helmCharts[] | select(.name == "flux-app") | .valuesInline.kubeStateMetrics.enabled) = false' $(TMP_BASE)/versions/$$($(YQ) '.resources[0] | split("/") | .[-1]' $(TMP_BASE)/giantswarm/kustomization.yaml)/kustomization.yaml
endif
ifeq ($(DISABLE_KYVERNO),1)
	@# This makes sense only for build-flux-app-cluster, but makes no harm to other targets
	$(YQ) e -i '.resources -= ["resource-kyverno-policies.yaml"]' $(TMP_BASE)/common/kustomization.yaml
endif
ifeq ($(DISABLE_VPA),1)
	$(YQ) e -i '(.helmCharts[] | select(.name == "flux-app") | .valuesInline.verticalPodAutoscaler.enabled) = false' $(TMP_BASE)/versions/$$($(YQ) '.resources[0] | split("/") | .[-1]' $(TMP_BASE)/giantswarm/kustomization.yaml)/kustomization.yaml
endif
ifeq ($(FORCE_CRDS),1)
	@# This makes sense only for build-flux-app-cluster, but makes no charm to other targets
	$(YQ) e -i '(.helmCharts[] | select(.name == "flux-app") | .valuesInline.crds.install) = true' $(TMP_BASE)/versions/$$($(YQ) '.resources[0] | split("/") | .[-1]' $(TMP_BASE)/giantswarm/kustomization.yaml)/kustomization.yaml
endif
ifeq ($(ENFORCE_PSS),1)
	@# This makes sense only for build-flux-app-cluster, but makes no charm to other targets
	$(YQ) e -i '(.helmCharts[] | select(.name == "flux-app") | .valuesInline.global.podSecurityStandards.enforced) = true' $(TMP_BASE)/versions/$$($(YQ) '.resources[0] | split("/") | .[-1]' $(TMP_BASE)/giantswarm/kustomization.yaml)/kustomization.yaml
endif
ifdef BOOTSTRAP_CLUSTER
ifneq ($(filter build-flux-app-giantswarm,$(MAKECMDGOALS)),)
	$(YQ) e -i '(.helmCharts[] | select(.name == "flux-app") | .valuesInline.cilium.enforce) = false' $(TMP_BASE)/versions/$$($(YQ) '.resources[0] | split("/") | .[-1]' $(TMP_BASE)/giantswarm/kustomization.yaml)/kustomization.yaml
	$(YQ) e -i '(.helmCharts[] | select(.name == "flux-app") | .valuesInline.podMonitors.enabled) = false' $(TMP_BASE)/versions/$$($(YQ) '.resources[0] | split("/") | .[-1]' $(TMP_BASE)/giantswarm/kustomization.yaml)/kustomization.yaml
	$(YQ) e -i '(.helmCharts[] | select(.name == "flux-app") | .valuesInline.policyException.enforce) = false' $(TMP_BASE)/versions/$$($(YQ) '.resources[0] | split("/") | .[-1]' $(TMP_BASE)/giantswarm/kustomization.yaml)/kustomization.yaml
endif
endif
ifneq ($(filter build-flux-app-giantswarm,$(MAKECMDGOALS)),)
	$(if $(filter 1,$(ENFORCE_PSS)), \
		$(YQ) eval 'del(.patches[] | select(.target.kind == "PodSecurityPolicy")) | del(.patchesStrategicMerge[] | select(. == "patch-pvc-psp.yaml")) | del(.patches[] | select(.target.kind == "PrivilegedPodSecurityPolicy")) | (.patches[] | select(.target.kind == "ClusterRole" and .target.name == "crd-controller")).patch = "- op: replace\n  path: /metadata/name\n  value: crd-controller-giantswarm"' -i  $(TMP_BASE)/common/kustomization.yaml)
endif
	$(KUSTOMIZE) build --load-restrictor LoadRestrictionsNone --enable-helm --helm-command="$(HELM)" $(TMP_BASE)/giantswarm -o output/flux-app-v${FLUX_MAJOR_VERSION}-giantswarm.yaml
	rm -rf $(TMP_BASE)

.PHONY: $(BUILD_MC_TARGETS)
$(BUILD_MC_TARGETS): $(KUSTOMIZE) $(HELM) $(YQ)
	@echo "====> $@"
	mkdir -p output
	$(KUSTOMIZE) build --enable-alpha-plugins --load-restrictor LoadRestrictionsNone --enable-helm --helm-command="$(HELM)" management-clusters/$(subst build-,,$@) > output/$(subst build-,,$@).prep.yaml
	echo '---' >> output/$(subst build-,,$@).prep.yaml
	$(KUSTOMIZE) build --enable-alpha-plugins --load-restrictor LoadRestrictionsNone --enable-helm --helm-command="$(HELM)" management-clusters/$(subst build-,,$@)/extras >> output/$(subst build-,,$@).prep.yaml
	# envsubst does not support shell format like ${var:=default_value} so we must extract it
	grep -o -E '\$${[_[:alpha:]][_[:alpha:][:digit:]]+:=[[:alpha:][:digit:]]*}' output/$(subst build-,,$@).prep.yaml | tr -d '$${}:' |  xargs -I{} echo export {} | uniq >> output/$(subst build-,,$@).env
	# remove variables with default values set
	[ $(GNU_SED) -eq 0 ] && sed -i -E "s/\{([_[:alpha:]][_[:alpha:][:digit:]]+):=[[:alpha:][:digit:]]*\}/\{\1\}/g" output/$(subst build-,,$@).prep.yaml || :
	[ $(GNU_SED) -eq 1 ] && sed -i "" -E "s/\{([_[:alpha:]][_[:alpha:][:digit:]]+):=[[:alpha:][:digit:]]*\}/\{\1\}/g" output/$(subst build-,,$@).prep.yaml || :
	# extract variables from the `flux` Kustomization CR
	$(YQ) e 'select(.kind == "Kustomization") | select(.metadata.name == "flux") | .spec.postBuild.substitute.[] | "export " + key + "=" + @sh' output/$(subst build-,,$@).prep.yaml >> output/$(subst build-,,$@).env
	# extract variables as scope for `envsubst` to not risk replacing too much
	#$(YQ) e 'select(.kind == "Kustomization") | select(.metadata.name == "flux") | .spec.postBuild.substitute.[] | "$$$$" + key' output/$(subst build-,,$@).prep.yaml | xargs | tr ' ' ':' >> output/$(subst build-,,$@).envsubst
	sed 's/export /$$$$/g' output/$(subst build-,,$@).env | cut -d'=' -f1 | tr '\n' ':' >> output/$(subst build-,,$@).envsubst
	# add the extracted scope to `.env` file
	echo "export envsubst_scope=\$$(cat output/$(subst build-,,$@).envsubst)" >> output/$(subst build-,,$@).env
	# run the substitution
	. output/$(subst build-,,$@).env && cat output/$(subst build-,,$@).prep.yaml | envsubst "$$envsubst_scope" > output/$(subst build-,,$@).yaml
	$(if $(filter 1,$(ENFORCE_PSS)), \
	    $(YQ) eval 'select(.kind != "PodSecurityPolicy" or (.kind == "PodSecurityPolicy" and .metadata.name != "flux-app-pvc-psp" and .metadata.name != "flux-app-pvc-psp-giantswarm"))' -i output/$(subst build-,,$@).yaml; \
	    $(YQ) eval 'del(.rules[] | select(.resources[] == "podsecuritypolicies" and .resourceNames[] == "flux-app-pvc-psp"))' -i output/$(subst build-,,$@).yaml; \
	    $(YQ) eval 'del(.rules[] | select(.resources[] == "podsecuritypolicies" and .resourceNames[] == "flux-app-pvc-psp-giantswarm"))' -i output/$(subst build-,,$@).yaml)
	[ $(GNU_SED) -eq 0 ] && sed -i 's/$$$${/$${/g' output/$(subst build-,,$@).yaml || sed -i "" 's/$$$${/$${/g' output/$(subst build-,,$@).yaml
	# filter out resources opting out of rendering via the `bootstrap.giantswarm.io/render: disabled` annotation
	$(YQ) eval 'select(.metadata.annotations."bootstrap.giantswarm.io/render" != "disabled")' -i output/$(subst build-,,$@).yaml
	rm -f output/$(subst build-,,$@).prep.yaml output/$(subst build-,,$@).env output/$(subst build-,,$@).envsubst

$(KUSTOMIZE): ## Download kustomize locally if necessary.
	@echo "====> $@"
	mkdir -p $(dir $@)
	curl -sfL "https://github.com/kubernetes-sigs/kustomize/releases/download/kustomize%2F$(KUSTOMIZE_VERSION)/kustomize_$(KUSTOMIZE_VERSION)_$(OS)_$(ARCH).tar.gz" | tar zxv -C $(dir $@)
	chmod +x $@

# The version pin keeps CI on a known release; DEVCTL_UNSAFE_FORCE_VERSION in the
# recipe that runs it lets devctl start when a newer release exists.
$(DEVCTL): ## Download devctl locally if necessary.
	@echo "====> $@"
	mkdir -p $(dir $@)
	curl -sfL -o $@ https://github.com/giantswarm/devctl/releases/download/$(DEVCTL_VERSION)/devctl-$(OS)-$(ARCH)
	chmod +x $@

$(HELM): ## Download helm locally if necessary.
	@echo "====> $@"
	curl https://raw.githubusercontent.com/helm/helm/main/scripts/get-helm-3 | HELM_INSTALL_DIR=$(dir $@) USE_SUDO=false bash

$(YQ): ## Download yq locally if necessary.
	@echo "====> $@"
	mkdir -p $(dir $@)
	curl -sfL https://github.com/mikefarah/yq/releases/download/v$(YQ_VERSION)/yq_$(OS)_$(ARCH) > $@
	chmod +x $@

silences-validate: $(YQ) ## Validate silences
	@echo "====> $@"

	./tools/silences-validate.sh $(directory)

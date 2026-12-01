# Makefile — package NGM's legacy PHP as .rpm/.deb and ship them to repo.nixpal.com.
#
# Every package is built inside a container of its target distro (podman), because
# PHP links the distro's own libraries: an EL10 build does not run on EL9 or Debian.
# Nothing is installed on the host. See `make help`.
#
#   make rpm                 every minor for EL9 + EL10        -> dist/el9, dist/el10
#   make deb                 every minor for Debian 12 + 13    -> dist/deb12, dist/deb13
#   make pkg DISTRO=el10 MINOR=7.4    one minor on one distro (+ common + meta)
#   make sync                upload dist/ to repo.nixpal.com:~/packages/php/<distro>/
#   make release             rpm + deb + checksums + git tag/GitHub release (+ sync)
#
# Packages: ngm-php-common (private OpenSSL/curl/libmcrypt), ngm-phpNN per minor,
# and ngm-php, the metapackage that requires every ngm-phpNN in MINORS: install
# `ngm-php` once and a minor added later arrives with the next upgrade.

MINORS       ?= 5.3 5.6 7.0 7.1 7.2 7.3 7.4
RPM_DISTROS  ?= el9 el10
DEB_DISTROS  ?= deb12 deb13
DISTRO       ?= el10
MINOR        ?= 7.4

# Container runtime. Rootless podman from your own terminal; `PODMAN="sudo podman"`
# when no login session holds it open (rootless containers die with the session
# unless the user lingers).
PODMAN       ?= podman
JOBS         ?= $(shell nproc 2>/dev/null || echo 4)
PKG_STAMP    ?= $(shell date -u +%Y%m%d%H%M)
# evaluated once: every package of one run carries the same release, and the
# recursive $(MAKE) calls inherit it through the environment
override PKG_STAMP := $(PKG_STAMP)
export PKG_STAMP
REL_DATE     := $(shell date -u +%Y.%m.%d)
TAG          ?= pkg-$(REL_DATE)

DIST_DIR     := dist
CACHE_DIR    := .cache

image_el9    := quay.io/almalinuxorg/almalinux:9
image_el10   := quay.io/almalinuxorg/almalinux:10
image_deb12  := mirror.gcr.io/library/debian:12
image_deb13  := mirror.gcr.io/library/debian:13

# Builder image per distro = base + build.sh's own install_deps (+ rpmbuild /
# dpkg-dev). Tagged by build.sh's hash, so a dependency change rebuilds it.
DEPS_HASH    := $(shell sha256sum build.sh | cut -c1-12)
builder       = ngm-php-builder:$(1)-$(DEPS_HASH)

# --- remote (same host and layout as cfm's `make sync`) ---
REMOTE_USER  ?= chris
REMOTE_HOST  ?= repo.nixpal.com
REMOTE_PORT  ?= 65535
REMOTE_DIR   ?= ~/packages/php
SYNC_ON_RELEASE ?= 1
RSYNC_FLAGS  ?= -av --partial --inplace
SSH_CMD      ?= ssh -p $(REMOTE_PORT)

# run_mkpkg <distro> <mkpkg target> <extra -e args>
define run_mkpkg
	@mkdir -p $(DIST_DIR)/$(1) $(CACHE_DIR)/$(1)/opt $(CACHE_DIR)/$(1)/build
	$(PODMAN) run --rm --network host \
	  -v "$(CURDIR)":/src:ro,z \
	  -v "$(CURDIR)/$(CACHE_DIR)/$(1)/opt":/opt/ngm/php:z \
	  -v "$(CURDIR)/$(CACHE_DIR)/$(1)/build":/build:z \
	  -v "$(CURDIR)/$(DIST_DIR)/$(1)":/out:z \
	  -e DISTRO=$(1) -e PKG_STAMP=$(PKG_STAMP) -e JOBS=$(JOBS) -e BUILD_ROOT=/build \
	  -e GIT_CONFIG_COUNT=1 -e GIT_CONFIG_KEY_0=safe.directory -e GIT_CONFIG_VALUE_0=/src \
	  $(3) $(call builder,$(1)) bash /src/packaging/linux/mkpkg.sh $(2)
endef

# build_distro <distro>: common, every minor, then the metapackage
define build_distro
	$(MAKE) --no-print-directory image DISTRO=$(1)
	$(call run_mkpkg,$(1),common,)
	$(foreach m,$(MINORS),$(call run_mkpkg,$(1),php,-e PHP_MINOR=$(m))
	)
	$(call run_mkpkg,$(1),meta,-e MINORS="$(MINORS)")
endef

.PHONY: help image images pkg rpm deb sync release checksums clean distclean

help: ## Show this help
	@echo ""
	@echo "Targets:"
	@grep -E '^[a-zA-Z_-]+:.*?## .*$$' Makefile | awk 'BEGIN {FS = ":.*?## "}; {printf "  \033[36m%-10s\033[0m %s\n", $$1, $$2}'
	@echo ""
	@echo "Variables: MINORS='$(MINORS)'  RPM_DISTROS='$(RPM_DISTROS)'  DEB_DISTROS='$(DEB_DISTROS)'"
	@echo "           DISTRO=$(DISTRO) MINOR=$(MINOR) (for pkg)   PODMAN='$(PODMAN)'"
	@echo ""

image: ## Build the builder image for DISTRO (cached by build.sh's hash)
	@test -n "$(image_$(DISTRO))" || { echo "unknown DISTRO '$(DISTRO)' (el9 el10 deb12 deb13)"; exit 2; }
	@if $(PODMAN) image exists $(call builder,$(DISTRO)); then \
	  echo "✓ $(call builder,$(DISTRO))"; \
	else \
	  ctx="$$(mktemp -d)"; cp build.sh "$$ctx/"; \
	  printf '%s\n' \
	    'FROM $(image_$(DISTRO))' \
	    'COPY build.sh /tmp/build.sh' \
	    'RUN bash -c "set -e; export ENABLE_SNUFFLEUPAGUS=1; source /tmp/build.sh; install_deps; \
	      if command -v dnf >/dev/null; then dnf install -y rpm-build git && dnf clean all; \
	      else apt-get install -y --no-install-recommends dpkg-dev git && rm -rf /var/lib/apt/lists/*; fi"' \
	    > "$$ctx/Containerfile"; \
	  echo "→ building $(call builder,$(DISTRO))"; \
	  $(PODMAN) build --network host -t $(call builder,$(DISTRO)) "$$ctx" || { rm -rf "$$ctx"; exit 1; }; \
	  rm -rf "$$ctx"; \
	fi

images: ## Build every distro's builder image
	@for d in $(RPM_DISTROS) $(DEB_DISTROS); do $(MAKE) --no-print-directory image DISTRO=$$d || exit 1; done

pkg: image ## One MINOR on one DISTRO, with ngm-php-common and the ngm-php metapackage
	$(call run_mkpkg,$(DISTRO),common,)
	$(call run_mkpkg,$(DISTRO),php,-e PHP_MINOR=$(MINOR))
	$(call run_mkpkg,$(DISTRO),meta,-e MINORS="$(MINORS)")
	@ls -1 $(DIST_DIR)/$(DISTRO)

rpm: ## Every minor for every RPM distro (EL9 + EL10)
	$(foreach d,$(RPM_DISTROS),$(call build_distro,$(d))
	)
	@echo "✅ RPMs under $(addprefix $(DIST_DIR)/,$(RPM_DISTROS))"

deb: ## Every minor for every Debian distro (12 + 13)
	$(foreach d,$(DEB_DISTROS),$(call build_distro,$(d))
	)
	@echo "✅ DEBs under $(addprefix $(DIST_DIR)/,$(DEB_DISTROS))"

checksums: ## Write dist/SHA256SUMS over every package
	@cd $(DIST_DIR) && find . -type f \( -name '*.rpm' -o -name '*.deb' \) | LC_ALL=C sort | xargs -r sha256sum > SHA256SUMS
	@echo "✅ $(DIST_DIR)/SHA256SUMS ($$(wc -l < $(DIST_DIR)/SHA256SUMS) packages)"

# Uploads into ~/packages/php/<distro>/: a directory of its own, because the
# cfm-style publish scripts on the repo host take ~/packages/{rpm,deb}/*
# into ONE el/ repo and ONE apt dist, and a PHP package is per distro release.
sync: ## Upload dist/<distro>/ to repo.nixpal.com:~/packages/php/<distro>/
	@set -euo pipefail; \
	dirs="$$(cd $(DIST_DIR) 2>/dev/null && ls -d */ 2>/dev/null | tr -d /)"; \
	[ -n "$$dirs" ] || { echo "❌ nothing in $(DIST_DIR)/ — run make rpm / make deb first"; exit 1; }; \
	echo "🌐 Syncing to $(REMOTE_USER)@$(REMOTE_HOST):$(REMOTE_DIR)"; \
	for d in $$dirs; do \
	  $(SSH_CMD) $(REMOTE_USER)@$(REMOTE_HOST) "mkdir -p $(REMOTE_DIR)/$$d"; \
	  echo "→ $$d"; \
	  rsync $(RSYNC_FLAGS) -e "$(SSH_CMD)" --include='*.rpm' --include='*.deb' --exclude='*' \
	    "$(DIST_DIR)/$$d/" "$(REMOTE_USER)@$(REMOTE_HOST):$(REMOTE_DIR)/$$d/"; \
	done; \
	[ -f $(DIST_DIR)/SHA256SUMS ] && rsync $(RSYNC_FLAGS) -e "$(SSH_CMD)" $(DIST_DIR)/SHA256SUMS "$(REMOTE_USER)@$(REMOTE_HOST):$(REMOTE_DIR)/" || true; \
	echo "✅ Remote sync complete."

# release: build everything, checksum it, tag the commit it was built from and
# publish a GitHub release whose notes list each package's PHP + CloudLinux
# series (no assets: packages ship through `make sync`, like cfm).
release: rpm deb checksums ## rpm + deb + SHA256SUMS + git tag + GitHub release (+ sync)
	@set -euo pipefail; \
	[ -z "$$(git status --porcelain -- build.sh patches patches-local ioncube packaging)" ] || \
	  { echo "❌ uncommitted changes in build inputs — a release must match a commit"; exit 1; }; \
	notes="$$(mktemp)"; \
	{ echo "Packages built from $$(git rev-parse --short=12 HEAD) for: $(RPM_DISTROS) $(DEB_DISTROS)"; echo; \
	  echo "| minor | PHP | CloudLinux series |"; echo "|---|---|---|"; \
	  for m in $(MINORS); do n=$${m//./}; \
	    rel="$$(PHP_MINOR=$$m bash -c 'source ./build.sh >/dev/null && echo $$PHP_RELEASE')"; \
	    cl="$$(awk -F'\t' '$$1=="srpm_release"{print $$2}' patches/$$n/SOURCE 2>/dev/null)"; \
	    echo "| $$m | $$rel | $${cl:-—} |"; \
	  done; echo; echo '```'; cat $(DIST_DIR)/SHA256SUMS; echo '```'; } > "$$notes"; \
	if git rev-parse -q --verify "refs/tags/$(TAG)" >/dev/null; then echo "↻ tag $(TAG) exists"; \
	else git tag -a "$(TAG)" -m "ngm-php packages $(REL_DATE)" && git push origin "$(TAG)"; fi; \
	if command -v gh >/dev/null; then \
	  gh release view "$(TAG)" >/dev/null 2>&1 || gh release create "$(TAG)" --title "ngm-php $(REL_DATE)" --notes-file "$$notes"; \
	else echo "⚠️  gh not found — tag pushed, no GitHub release"; fi; \
	rm -f "$$notes"
	@if [ "$(SYNC_ON_RELEASE)" = "1" ]; then $(MAKE) --no-print-directory sync; fi

clean: ## Remove built packages (dist/)
	rm -rf $(DIST_DIR)

distclean: clean ## Also remove the per-distro build caches (.cache/)
	rm -rf $(CACHE_DIR)

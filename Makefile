# Makefile — package NGM's legacy PHP as ONE .rpm and ONE .deb per package, the
# cfm-edge way, and ship them to repo.nixpal.com.
#
# Everything is built once, inside an EL9 container (podman): EL9 has the oldest
# glibc we target, so the same binaries run on EL9, EL10, Debian 12 and 13. The
# few libraries whose soname differs between those are bundled (see
# packaging/linux/mkpkg.sh). Nothing is installed on the host.
#
# The update loop:   git pull  &&  make release  &&  make sync
#
#   make packages              every minor -> dist/rpm/*.rpm + dist/deb/*.deb
#   make pkg MINOR=7.4         one minor (+ ngm-php-common + ngm-php)
#   make test                  install them on clean EL9/EL10/Debian 12/13 + smoke
#   make release               packages + test + SHA256SUMS + git tag
#   make tag                   the last step alone, for an already tested dist/
#   make sync                  upload to repo.nixpal.com, like cfm (rpm/, deb/)
#
# Packages: ngm-php (metapackage: install this one), ngm-phpNN per minor,
# ngm-php-common (private OpenSSL/curl/libmcrypt + bundled libraries).

MINORS        ?= 5.3 5.6 7.0 7.1 7.2 7.3 7.4
MINOR         ?= 7.4
TEST_IMAGES   ?= quay.io/almalinuxorg/almalinux:9 quay.io/almalinuxorg/almalinux:10 \
                 mirror.gcr.io/library/debian:12 mirror.gcr.io/library/debian:13
BUILD_IMAGE   ?= quay.io/almalinuxorg/almalinux:9

# Container runtime: rootless podman from your terminal. PODMAN="sudo podman"
# when no login session keeps it alive (rootless containers die with the
# session unless the user lingers).
PODMAN        ?= podman
JOBS          ?= $(shell nproc 2>/dev/null || echo 4)
PKG_STAMP     ?= $(shell date -u +%Y%m%d%H%M)
override PKG_STAMP := $(PKG_STAMP)
export PKG_STAMP
REL_DATE      := $(shell date -u +%Y.%m.%d)

# what shapes the packaged binaries (release: must be committed; tag: must not
# have changed since dist/ was built). Tests and docs are left out on purpose.
BUILD_INPUTS  := build.sh patches patches-local ioncube Makefile \
                 packaging/linux/mkpkg.sh packaging/linux/cpanel-scl.sh \
                 tools/elf-drop-verneed.py

DIST_DIR      := dist
CACHE_DIR     := .cache

# builder = EL9 + build.sh's own install_deps + packaging tools; tagged by the
# hash of build.sh, so a dependency change rebuilds it
DEPS_HASH     := $(shell sha256sum build.sh | cut -c1-12)
BUILDER       := ngm-php-builder:el9-$(DEPS_HASH)

# --- remote: the same host, user and upload dirs as cfm's `make sync` ---
REMOTE_USER   ?= chris
REMOTE_HOST   ?= repo.nixpal.com
REMOTE_PORT   ?= 65535
REMOTE_DIR    ?= ~/packages
RSYNC_FLAGS   ?= -av --partial --inplace
SSH_CMD       ?= ssh -p $(REMOTE_PORT)

# run_mkpkg <mkpkg target> <extra -e args>
define run_mkpkg
	@mkdir -p $(DIST_DIR) $(CACHE_DIR)/opt $(CACHE_DIR)/build
	$(PODMAN) run --rm --network host \
	  -v "$(CURDIR)":/src:ro,z \
	  -v "$(CURDIR)/$(CACHE_DIR)/opt":/opt/ngm/php:z \
	  -v "$(CURDIR)/$(CACHE_DIR)/build":/build:z \
	  -v "$(CURDIR)/$(DIST_DIR)":/out:z \
	  -e PKG_STAMP=$(PKG_STAMP) -e JOBS=$(JOBS) -e BUILD_ROOT=/build \
	  -e GIT_CONFIG_COUNT=1 -e GIT_CONFIG_KEY_0=safe.directory -e GIT_CONFIG_VALUE_0=/src \
	  $(2) $(BUILDER) bash /src/packaging/linux/mkpkg.sh $(1)
endef

.PHONY: help image pkg packages rpm deb test release tag checksums sync clean distclean

help: ## Show this help
	@echo ""
	@echo "Update loop:  git pull && make release && make sync"
	@echo ""
	@grep -E '^[a-zA-Z_-]+:.*?## .*$$' Makefile | awk 'BEGIN {FS = ":.*?## "}; {printf "  \033[36m%-10s\033[0m %s\n", $$1, $$2}'
	@echo ""
	@echo "Variables: MINORS='$(MINORS)'  MINOR=$(MINOR)  PODMAN='$(PODMAN)'  JOBS=$(JOBS)"
	@echo ""

image: ## Build the EL9 builder image (cached by build.sh's hash)
	@if $(PODMAN) image exists $(BUILDER); then echo "✓ $(BUILDER)"; else \
	  ctx="$$(mktemp -d)"; cp build.sh "$$ctx/"; \
	  printf '%s\n' \
	    'FROM $(BUILD_IMAGE)' \
	    'COPY build.sh /tmp/build.sh' \
	    'RUN bash -c "set -e; export ENABLE_SNUFFLEUPAGUS=1; source /tmp/build.sh; install_deps; dnf install -y rpm-build patchelf binutils python3 dpkg git && dnf clean all"' \
	    > "$$ctx/Containerfile"; \
	  echo "→ building $(BUILDER)"; \
	  $(PODMAN) build --network host -t $(BUILDER) "$$ctx"; rc=$$?; rm -rf "$$ctx"; exit $$rc; \
	fi

pkg: image ## One MINOR (+ ngm-php-common + the ngm-php metapackage)
	$(call run_mkpkg,common,)
	$(call run_mkpkg,php,-e PHP_MINOR=$(MINOR))
	$(call run_mkpkg,meta,-e MINORS="$(MINORS)")
	@ls -1 $(DIST_DIR)/rpm $(DIST_DIR)/deb

packages: image ## Every minor in MINORS -> dist/rpm + dist/deb
	$(call run_mkpkg,common,)
	@set -e; for m in $(MINORS); do \
	  $(MAKE) --no-print-directory _php MINOR=$$m; \
	done
	$(call run_mkpkg,meta,-e MINORS="$(MINORS)")
	@echo "✅ $$(ls $(DIST_DIR)/rpm | wc -l) rpm + $$(ls $(DIST_DIR)/deb | wc -l) deb under $(DIST_DIR)/"

.PHONY: _php
_php:
	$(call run_mkpkg,php,-e PHP_MINOR=$(MINOR))

rpm deb: packages ## (cfm habit) same as packages: one build yields both

test: ## Install dist/ on clean EL9, EL10, Debian 12, 13 and smoke-test every minor
	@set -e; for img in $(TEST_IMAGES); do \
	  echo "── $$img"; \
	  $(PODMAN) run --rm --network host -v "$(CURDIR)/$(DIST_DIR)":/pkgs:ro,z \
	    -v "$(CURDIR)/packaging/linux/smoke.sh":/smoke.sh:ro,z "$$img" bash /smoke.sh; \
	done
	@touch $(DIST_DIR)/.tested
	@echo "✅ smoke-tested on: $(TEST_IMAGES)"

checksums: ## dist/SHA256SUMS over every package
	@cd $(DIST_DIR) && find rpm deb -type f \( -name '*.rpm' -o -name '*.deb' \) | LC_ALL=C sort | xargs -r sha256sum > SHA256SUMS
	@echo "✅ $(DIST_DIR)/SHA256SUMS ($$(wc -l < $(DIST_DIR)/SHA256SUMS) packages)"

# release: a clean dist/, every package from THIS commit, tested, checksummed,
# and the commit tagged (packages ship through `make sync`, as with cfm).
release: ## Clean build of every minor + test + SHA256SUMS + git tag
	@[ -z "$$(git status --porcelain -- $(BUILD_INPUTS) packaging/linux/smoke.sh test-openssl35*.sh)" ] || \
	  { echo "❌ uncommitted changes in build inputs: a release must match a commit"; exit 1; }
	rm -rf $(DIST_DIR)
	$(MAKE) --no-print-directory packages
	$(MAKE) --no-print-directory test
	$(MAKE) --no-print-directory tag

# tag: finish a release whose dist/ is already built and tested (e.g. after a
# test-only fix): SHA256SUMS + tag the commit + push the tag.
tag: ## SHA256SUMS + git tag for an already built and tested dist/
	@[ -f $(DIST_DIR)/.tested ] && [ -z "$$(find $(DIST_DIR)/rpm $(DIST_DIR)/deb -newer $(DIST_DIR)/.tested -type f)" ] || \
	  { echo "❌ dist/ is not tested (or changed since): make test first"; exit 1; }
	@[ -s $(DIST_DIR)/BUILT_FROM ] || { echo "❌ $(DIST_DIR)/BUILT_FROM missing: these packages predate it, rebuild"; exit 1; }
	@for c in $$(cat $(DIST_DIR)/BUILT_FROM); do \
	  git diff --quiet "$$c" HEAD -- $(BUILD_INPUTS) || \
	    { echo "❌ dist/ was built from $$c, and its build inputs changed since: rebuild before tagging"; exit 1; }; \
	done
	@stamp="$$(ls $(DIST_DIR)/rpm | sed -n 's/^ngm-php-common-.*-1\.\([0-9]\{12\}\)\..*/\1/p' | head -1)"; \
	tag="pkg-$(REL_DATE)-$${stamp:-$(PKG_STAMP)}"; \
	git tag -a "$$tag" -m "ngm-php packages $${stamp} ($(MINORS))" && \
	  { git push -q origin "$$tag" && echo "🏷  $$tag pushed" || echo "⚠️  tag $$tag is local: git push origin $$tag"; }

# Into the same upload dirs as cfm: the repo host's repos-update.sh signs the
# rpms into el/ and puts the newest .deb of each package into the apt repo.
sync: ## Upload dist/ (tested) to repo.nixpal.com:~/packages/{rpm,deb}/
	@set -euo pipefail; \
	[ -f $(DIST_DIR)/.tested ] && [ -z "$$(find $(DIST_DIR)/rpm $(DIST_DIR)/deb -newer $(DIST_DIR)/.tested -type f)" ] || \
	  { echo "❌ dist/ is not tested (or changed since): make test first"; exit 1; }; \
	echo "🌐 Syncing to $(REMOTE_USER)@$(REMOTE_HOST):$(REMOTE_DIR)"; \
	$(SSH_CMD) $(REMOTE_USER)@$(REMOTE_HOST) "mkdir -p $(REMOTE_DIR)/rpm $(REMOTE_DIR)/deb"; \
	rsync $(RSYNC_FLAGS) -e "$(SSH_CMD)" $(DIST_DIR)/rpm/*.rpm "$(REMOTE_USER)@$(REMOTE_HOST):$(REMOTE_DIR)/rpm/"; \
	rsync $(RSYNC_FLAGS) -e "$(SSH_CMD)" $(DIST_DIR)/deb/*.deb "$(REMOTE_USER)@$(REMOTE_HOST):$(REMOTE_DIR)/deb/"; \
	echo "✅ uploaded; publish on the repo host with: ./repos-update.sh"

clean: ## Remove dist/
	rm -rf $(DIST_DIR)

distclean: clean ## Also remove the build cache (.cache/)
	rm -rf $(CACHE_DIR)

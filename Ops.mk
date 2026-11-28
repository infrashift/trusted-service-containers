# Ops.mk -- operational targets for trusted-service-containers.
#
# Usage:
#   make -f Ops.mk help
#   make -f Ops.mk validate
#   make -f Ops.mk verify-pins
#   make -f Ops.mk list-images target_namespace=development
#   make -f Ops.mk clean-ghcr-namespace target_namespace=development
#
# Two bugs from the reference repo's Ops.mk are deliberately fixed here:
#   1. Its `ifndef target_namespace / $(error ...)` sat at makefile top level,
#      so the error fired at PARSE time for every invocation -- including
#      `make -f Ops.mk help` and `make -f Ops.mk` with no target at all. The
#      guard here lives inside the recipe, where it belongs.
#   2. Its REPO/PKG_PREFIX were hardcoded to a stale repo name that disagreed
#      with the actual repository. Here they are derived from git.

SHELL := /bin/bash
.ONESHELL:
.SHELLFLAGS := -eu -o pipefail -c
.SILENT:

VERSIONS   := versions.json
POLICY_DIR := .github/pdp
OPA        ?= opa
GITLEAKS   ?= gitleaks

ORG        := infrashift
# basename then strip a trailing .git. The previous one-liner relied on a lazy
# quantifier that POSIX ERE does not have, so it left ".git" attached and every
# derived GHCR path was wrong -- invisible until a remote actually existed.
REPO_NAME  := $(shell git remote get-url origin 2>/dev/null | xargs -r basename | sed 's/\.git$$//')
REPO_NAME  := $(if $(REPO_NAME),$(REPO_NAME),trusted-service-containers)
PKG_PREFIX := $(REPO_NAME)
REGISTRY   := ghcr.io/$(ORG)/$(REPO_NAME)

# One package per service, both tracks. Mirror services publish their variants
# as tags on one package, so the package list is just the image keys.
IMAGES        := $(shell jq -r '.images | keys[]' $(VERSIONS) 2>/dev/null)
MIRROR_IMAGES := $(shell jq -r '[.images | to_entries[] | select(.value.kind=="mirror") | .key] | .[]' $(VERSIONS) 2>/dev/null)
BUILD_IMAGES  := $(shell jq -r '[.images | to_entries[] | select(.value.kind=="build")  | .key] | .[]' $(VERSIONS) 2>/dev/null)
PACKAGE_IMAGES := $(shell jq -r '[.images | to_entries[] | select(.value.kind=="package") | .key] | .[]' $(VERSIONS) 2>/dev/null)
NATIVE_IMAGES := $(shell jq -r '[.images | to_entries[] | select(.value.kind=="native") | .key] | .[]' $(VERSIONS) 2>/dev/null)

define guard_namespace
	if [ -z "$(target_namespace)" ]; then
		echo "error: target_namespace is required (e.g. target_namespace=development)" >&2
		exit 2
	fi
	case "$(target_namespace)" in
		development|trusted|quarantine) : ;;
		*) echo "error: target_namespace must be development, trusted or quarantine" >&2; exit 2 ;;
	esac
endef

.PHONY: help
help:
	echo "trusted-service-containers -- Ops.mk"
	echo
	echo "  validate              schema + gitleaks + rego + workflow/shell lint + policy tests"
	echo "  lint-workflows        cross-workflow drift checks (guard, context, paths, perms)"
	echo "  lint-containerfiles   Containerfile shape + versions.json agreement"
	echo "  lint-skills           every documented file path resolves"
	echo "  check-locks           native python locks against their sha256 pins and hash-only format"
	echo "  check-wiki            okfw schema + OKF format + no dangling links in .okfw/"
	echo "  test-scripts          drift-upstream.sh, propose-drift.sh, provenance-mode.sh, the release Gate step, the review/release summaries and the private source path against fixtures and stubs"
	echo "  check-private-packages  every GHCR package a private-source image needs exists and is private (needs gh auth; ADR-013)"
	echo "  policy-test           opa check --strict, opa fmt, opa test --threshold 85"
	echo "  repo-gate             evaluate data.tsc.pdp.repo_decision against this tree"
	echo "  verify-pins           re-resolve every upstream, base, crosscheck and package pin"
	echo "  verify-mirror-pins    mirror-track pins only"
	echo "  verify-build-pins     build/package/native base and builder, toolchain + crosscheck pins only"
	echo "  verify-package-pins   package-track NEVRAs in their repository, and the live signing keys"
	echo "  list-images           target_namespace=development|trusted|quarantine"
	echo "  clean-ghcr-namespace  target_namespace=development  (refuses trusted/)"
	echo
	echo "  registry: $(REGISTRY)"
	echo "  images:   $(words $(IMAGES)) ($(words $(MIRROR_IMAGES)) mirror, $(words $(BUILD_IMAGES)) build, $(words $(PACKAGE_IMAGES)) package, $(words $(NATIVE_IMAGES)) native)"

.PHONY: validate
validate: check-versions check-schema check-keyring check-locks check-gitleaks-config check-no-orphan-rego lint-workflows lint-containerfiles lint-skills check-wiki lint-shell test-scripts policy-test
	echo "OK: repository validation passed"

.PHONY: check-versions
check-versions:
	jq -e . $(VERSIONS) >/dev/null || { echo "error: $(VERSIONS) is not valid JSON" >&2; exit 1; }
	# Every digest field must be a real sha256. Placeholders (all zeros) are
	# structurally valid on purpose -- they are caught at mirror time by
	# PIN_MISMATCH against the live registry -- but a malformed one fails here.
	bad=$$(jq -r '[.. | objects | select(has("digest")) | .digest] | map(select(test("^sha256:[a-f0-9]{64}$$") | not)) | .[]' $(VERSIONS))
	if [ -n "$$bad" ]; then echo "error: malformed digest(s):" >&2; echo "$$bad" >&2; exit 1; fi
	# Warn loudly about unresolved placeholders so they cannot ship silently.
	ph=$$(jq -r '[.images | to_entries[] | .key as $$k | (.value.variants // {}) | to_entries[] | select(.value.digest == "sha256:0000000000000000000000000000000000000000000000000000000000000000") | $$k + "/" + .key] | .[]' $(VERSIONS))
	if [ -n "$$ph" ]; then
		echo "warning: unresolved digest placeholders (need an authenticated dhi.io login; see SETUP-ENVIRONMENTS.md):" >&2
		echo "$$ph" | sed 's/^/  /' >&2
	fi
	# A pinned shortCommit that is not a prefix of its commit would silently
	# stamp a wrong string into the binary and break the cross-check.
	jq -r '.sources | to_entries[] | select(.value.shortCommit) | [.key, .value.commit, .value.shortCommit] | @tsv' $(VERSIONS) \
	| while IFS=$$'\t' read -r k c sc; do
		case "$$c" in "$$sc"*) : ;; *) echo "error: sources.$$k.shortCommit '$$sc' is not a prefix of commit '$$c'" >&2; exit 1 ;; esac
	done
	echo "OK: $(VERSIONS)"

.PHONY: check-schema
check-schema:
	python3 scripts/validate-schema.py

.PHONY: check-locks
check-locks:
	./scripts/check-locks.sh

.PHONY: check-keyring
check-keyring:
	# Every vendored key or root under .github/pdp/keyring/ has a .sha256
	# sidecar in `sha256sum -c` format. The sidecar is what a reviewer reads
	# as the pin; this makes it load-bearing rather than decorative.
	(cd .github/pdp/keyring && for s in *.sha256; do sha256sum -c --quiet "$$s" || { echo "error: keyring sidecar $$s does not match its file" >&2; exit 1; }; done)
	for f in .github/pdp/keyring/*.pub .github/pdp/keyring/*.crt .github/pdp/keyring/*.asc .github/pdp/keyring/*.json; do [ -f "$$f" ] || continue; [ -f "$$f.sha256" ] || { echo "error: $$f has no .sha256 sidecar" >&2; exit 1; }; done
	# A package repository key (ADR-009) is pinned three times: the sidecar,
	# packageRepos.<r>.<arch>.signerFileSha256, and signerFingerprint. All three must
	# describe the committed file, which must hold exactly one primary key.
	jq -r '.packageRepos // {} | to_entries[] | .key as $$r | .value | to_entries[] | select(.key == "amd64" or .key == "arm64") | [$$r, .key, .value.key, .value.signerFileSha256, .value.signerFingerprint] | @tsv' $(VERSIONS) \
	| while IFS=$$'\t' read -r r a key sha fpr; do
		[ -f "$$key" ] || { echo "error: packageRepos.$$r.$$a.key $$key does not exist" >&2; exit 1; }
		got=$$(sha256sum "$$key" | cut -d' ' -f1)
		[ "$$got" = "$$sha" ] || { echo "error: packageRepos.$$r.$$a.signerFileSha256 is $$sha but $$key has $$got" >&2; exit 1; }
		side=$$(cut -d' ' -f1 "$$key.sha256")
		[ "$$side" = "$$sha" ] || { echo "error: $$key.sha256 says $$side but packageRepos.$$r.$$a.signerFileSha256 is $$sha" >&2; exit 1; }
		cols=$$(GNUPGHOME=$$(mktemp -d) gpg --batch --with-colons --show-keys "$$key" 2>/dev/null)
		[ "$$(grep -c '^pub:' <<<"$$cols")" = 1 ] || { echo "error: $$key must hold exactly one primary key" >&2; exit 1; }
		gfpr=$$(awk -F: '/^pub:/ { p = 1; next } p && /^fpr:/ { print $$10; exit }' <<<"$$cols")
		[ "$$gfpr" = "$$fpr" ] || { echo "error: packageRepos.$$r.$$a.signerFingerprint is $$fpr but $$key has $$gfpr" >&2; exit 1; }
	done
	echo "OK: keyring sidecars match; package keys match their sha256 and fingerprint pins"

.PHONY: check-gitleaks-config
check-gitleaks-config:
	# The reference shipped a 0-byte .gitleaks.toml. gitleaks reads an empty
	# config as ZERO RULES, scans nothing, and exits 0 -- indistinguishable
	# from a clean scan. This is guard #2 of three; the third is in the policy.
	bytes=$$(stat -c%s .gitleaks.toml)
	if [ "$$bytes" -lt 64 ]; then echo "error: .gitleaks.toml is $$bytes bytes -- an empty config disables every rule" >&2; exit 1; fi
	grep -qE 'useDefault[[:space:]]*=[[:space:]]*true' .gitleaks.toml || { echo "error: .gitleaks.toml must extend the default ruleset" >&2; exit 1; }
	echo "OK: .gitleaks.toml ($$bytes bytes, extends defaults)"

.PHONY: check-no-orphan-rego
check-no-orphan-rego:
	./scripts/check-no-orphan-rego.sh

.PHONY: lint-workflows
lint-workflows:
	./scripts/lint-workflows.sh

.PHONY: lint-containerfiles
lint-containerfiles:
	./scripts/lint-containerfiles.sh

.PHONY: lint-skills
lint-skills:
	./scripts/lint-skills.sh

.PHONY: check-wiki
check-wiki:
	# The OKF wiki in .okfw/ holds the issues, plans and findings. okfw is not
	# in tools.lock yet, so CI does not run this; `validate` does. A missing
	# okfw is an error, not a skip: a check that skips reads as a pass.
	command -v okfw >/dev/null || { echo "error: okfw not found on PATH; it is required to validate .okfw/" >&2; exit 1; }
	okfw validate --all
	okfw validate --okf >/dev/null
	# `graph-query dangling` exits 0 even when links are broken, and prints
	# `null` only when there are none. Anything else -- a list, or empty output
	# from a failed query -- fails the check.
	dangling=$$(okfw graph-query dangling --json)
	if [ "$$dangling" != "null" ]; then echo "error: dangling links in .okfw/:" >&2; echo "$$dangling" >&2; exit 1; fi
	echo "OK: .okfw/ wiki valid, no dangling links"

.PHONY: lint-shell
lint-shell:
	if command -v shellcheck >/dev/null 2>&1; then
		shellcheck -S warning scripts/*.sh
		echo "OK: shellcheck clean"
	else
		echo "warning: shellcheck not installed; skipping shell lint" >&2
	fi

.PHONY: test-scripts
test-scripts:
	./scripts/test-propose-drift.sh
	./scripts/test-drift-upstream.sh
	./scripts/test-provenance-mode.sh
	./scripts/test-release-gate.sh
	./scripts/test-artifact-summaries.sh
	./scripts/test-private-source.sh

.PHONY: policy-test
policy-test:
	$(OPA) check --strict $(POLICY_DIR)/
	out=$$($(OPA) fmt --list $(POLICY_DIR)/); if [ -n "$$out" ]; then echo "error: rego needs formatting:" >&2; echo "$$out" >&2; exit 1; fi
	$(OPA) test $(POLICY_DIR)/ | tail -1
	# --threshold prints the full coverage document on stdout; keep the summary,
	# drop the 300KB of line ranges.
	cov=$$($(OPA) test $(POLICY_DIR)/ --coverage --format json | jq -r '.coverage')
	printf 'coverage: %.1f%%\n' "$$cov"
	awk -v c="$$cov" 'BEGIN{ if (c+0 < 85) { print "error: coverage " c "% is below the 85% threshold" > "/dev/stderr"; exit 1 } }'

.PHONY: repo-gate
repo-gate:
	./scripts/repo-gate.sh

.PHONY: check-private-packages
check-private-packages:
	# ADR-013. Read-only: asks GHCR for the visibility of each package that a
	# private-source image needs. Run it after the one-time owner set-up, and
	# before the first pull request that builds a private image.
	./scripts/private-source.sh packages --check

.PHONY: verify-pins
verify-pins: verify-mirror-pins verify-build-pins verify-package-pins

.PHONY: verify-mirror-pins
verify-mirror-pins:
	echo "Re-resolving mirrored upstream tags..."
	stale=0
	while IFS=$$'\t' read -r key variant repo tag track pinned; do
		if [ "$$pinned" = "sha256:0000000000000000000000000000000000000000000000000000000000000000" ]; then
			printf '  %-16s %-8s PLACEHOLDER  (needs authenticated resolve)\n' "$$key" "$$variant"
			continue
		fi
		actual=$$(regctl manifest head --format '{{.GetDescriptor.Digest}}' "$$repo:$$tag" 2>/dev/null || echo '<unresolvable>')
		if [ "$$actual" = "$$pinned" ]; then
			printf '  %-16s %-8s current\n' "$$key" "$$variant"
		else
			printf '  %-16s %-8s STALE  pinned=%s actual=%s\n' "$$key" "$$variant" "$$pinned" "$$actual"
			stale=$$((stale + 1))
		fi
		# A track constraint means the TAG may also need to advance, not just the
		# digest behind it. Widening the track is a policy change, not a bump.
		printf '      track %s\n' "$$track"
	done < <(jq -r '.images | to_entries[] | select(.value.kind=="mirror") | .key as $$k | .value.upstreamRepo as $$r | .value.variants | to_entries[] | [$$k, .key, $$r, .value.tag, .value.track, .value.digest] | @tsv' $(VERSIONS))
	if [ "$$stale" -ne 0 ]; then echo "$$stale mirror pin(s) stale." >&2; exit 1; fi

.PHONY: verify-build-pins
verify-build-pins:
	echo "Checking build-track base images and crosscheck references..."
	stale=0
	while IFS=$$'\t' read -r key base_repo base_digest arch; do
		actual=$$(regctl manifest head --platform "linux/$$arch" --format '{{.GetDescriptor.Digest}}' "$$base_repo:latest" 2>/dev/null || echo '<unresolvable>')
		if [ "$$actual" = "$$base_digest" ]; then
			printf '  %-16s base %-6s current\n' "$$key" "$$arch"
		else
			printf '  %-16s base %-6s STALE  pinned=%s latest=%s\n' "$$key" "$$arch" "$$base_digest" "$$actual"
			stale=$$((stale + 1))
		fi
	done < <(jq -r '. as $$d | $$d.images | to_entries[] | select(.value.kind=="build" or .value.kind=="package" or .value.kind=="native") | .key as $$k | ([.value.base] + (if .value.kind=="native" then [.value.builder] else [] end) | unique[]) as $$b | .value.arches[] as $$a | [$$k, $$d.bases[$$b].image, $$d.bases[$$b][$$a].digest, $$a] | @tsv' $(VERSIONS))
	# Toolchains sit on a rolling tag that Go security releases move. A stale
	# one compiles every build-track image with a known-vulnerable stdlib --
	# go1.26 sat on 1.26.6 for five days past a Critical, until a review caught it.
	echo "Toolchains:"
	while IFS=$$'\t' read -r tc img tag arch pinned gover; do
		actual=$$(regctl manifest head --platform "linux/$$arch" --format '{{.GetDescriptor.Digest}}' "$$img:$$tag" 2>/dev/null || echo '<unresolvable>')
		shipped=$$(regctl image config "$$img@$$pinned" 2>/dev/null | jq -r '.config.Env[]? | select(startswith("GOLANG_VERSION=")) | ltrimstr("GOLANG_VERSION=")' || true)
		if [ "$$actual" != "$$pinned" ]; then
			printf '  %-16s %-6s STALE  pinned=%s %s=%s\n' "$$tc" "$$arch" "$$pinned" "$$tag" "$$actual"
			stale=$$((stale + 1))
		elif [ "$$shipped" != "$$gover" ]; then
			printf '  %-16s %-6s MISMATCH  pinned digest ships go%s, goVersion says go%s\n' "$$tc" "$$arch" "$${shipped:-?}" "$$gover"
			stale=$$((stale + 1))
		else
			printf '  %-16s %-6s current (go%s)\n' "$$tc" "$$arch" "$$gover"
		fi
	done < <(jq -r '.toolchains | to_entries[] | .key as $$t | .value as $$v | ($$v | keys[] | select(. == "amd64" or . == "arm64")) as $$a | [$$t, $$v.image, $$v.tag, $$a, $$v[$$a].digest, $$v.goVersion] | @tsv' $(VERSIONS))
	echo "Source pins:"
	jq -r '.sources | to_entries[] | .key as $$s | (if (.value.repos // empty) then (.value.repos | to_entries[] | "  \($$s)/\(.key)  \(.value.commit[0:12])") else "  \($$s)  \(.value.commit[0:12])" end)' $(VERSIONS)
	echo "Crosscheck pins:"
	jq -r '.images | to_entries[] | select(.value.kind=="build" and (.value | has("crosscheck"))) | .key as $$k | .value.crosscheck as $$c | $$c.arches // ["amd64","arm64"] | .[] as $$a | "  \($$k) \($$a)  \($$c[$$a].tag // "-")"' $(VERSIONS) 2>/dev/null || true
	# First-party entries (ADR-008) have no vendor reference to re-resolve.
	jq -r '.images | to_entries[] | select(.value.kind=="build" and (.value | has("firstParty"))) | "  \(.key)  first-party (no vendor binary)"' $(VERSIONS)
	echo "Native release archives (ADR-010):"
	while IFS=$$'\t' read -r src url sha; do
		live=$$(curl -fsSL --proto '=https' --retry 3 "$$url" 2>/dev/null | sha256sum | cut -d' ' -f1)
		if [ "$$live" = "$$sha" ]; then printf '  %-16s archive current  %s\n' "$$src" "$$url"
		else printf '  %-16s archive CHANGED  pinned=%s live=%s\n' "$$src" "$$sha" "$$live"; stale=$$((stale + 1)); fi
	done < <(jq -r '. as $$d | [$$d.images[] | select(.kind=="native" and .native.language=="c") | .source] | unique[] as $$s | [$$s, ($$d.sources[$$s].archive.url // ""), ($$d.sources[$$s].archive.sha256 // "")] | @tsv' $(VERSIONS))
	if [ "$$stale" -ne 0 ]; then echo "$$stale base or toolchain pin(s) stale." >&2; exit 1; fi

.PHONY: verify-package-pins
verify-package-pins:
	# Every pinned NEVRA must still be in its repository (PGDG keeps old
	# releases, but a pin that vanished would fail the next build), and the key
	# at keyUrl must still be the committed copy. A newer release inside the
	# track is drift-upstream.sh's job; this only proves the pins resolve.
	echo "Checking package-track NEVRAs and signing keys..."
	stale=0
	prim=$$(mktemp)
	while IFS=$$'\t' read -r img arch url; do
		href=$$(curl -fsSL --retry 3 "$$url/repodata/repomd.xml" | grep -oE 'href="repodata/[^"]*primary\.xml[^"]*"' | head -1 | sed -E 's/^href="//; s/"$$//')
		if [ -z "$$href" ] || ! curl -fsSL --retry 3 "$$url/$$href" -o "$$prim"; then
			printf '  %-16s %-6s UNREADABLE  %s\n' "$$img" "$$arch" "$$url"; stale=$$((stale + 1)); continue
		fi
		nevras=$$(case "$$href" in *.gz) gzip -dc "$$prim" ;; *.xz) xz -dc "$$prim" ;; *.zst) zstd -dcq "$$prim" ;; *) cat "$$prim" ;; esac \
			| grep -oE '<name>[^<]+</name>|<arch>[^<]+</arch>|<version epoch="[0-9]+" ver="[^"]+" rel="[^"]+"' \
			| paste - - - \
			| sed -E 's|<name>([^<]+)</name>\t<arch>([^<]+)</arch>\t<version epoch="[0-9]+" ver="([^"]+)" rel="([^"]+)"|\1-\3-\4.\2|')
		for n in $$(jq -r --arg i "$$img" --arg a "$$arch" '.images[$$i].packages[$$a][]' $(VERSIONS)); do
			if grep -qxF "$$n" <<<"$$nevras"; then printf '  %-16s %-6s present  %s\n' "$$img" "$$arch" "$$n"
			else printf '  %-16s %-6s MISSING  %s\n' "$$img" "$$arch" "$$n"; stale=$$((stale + 1)); fi
		done
	done < <(jq -r '. as $$d | $$d.images | to_entries[] | select(.value.kind=="package") | .key as $$k | .value.packages.repo as $$r | .value.arches[] as $$a | [$$k, $$a, $$d.packageRepos[$$r][$$a].baseurl] | @tsv' $(VERSIONS))
	rm -f "$$prim"
	while IFS=$$'\t' read -r r arch kurl pinned; do
		[ -n "$$kurl" ] || continue
		live=$$(curl -fsSL --retry 3 "$$kurl" | sha256sum | cut -d' ' -f1)
		if [ "$$live" = "$$pinned" ]; then printf '  %-16s %-6s key current\n' "$$r" "$$arch"
		else printf '  %-16s %-6s KEY CHANGED  pinned=%s live=%s\n' "$$r" "$$arch" "$$pinned" "$$live"; stale=$$((stale + 1)); fi
	done < <(jq -r '.packageRepos // {} | to_entries[] | .key as $$r | .value | to_entries[] | select(.key == "amd64" or .key == "arm64") | [$$r, .key, (.value.keyUrl // ""), .value.signerFileSha256] | @tsv' $(VERSIONS))
	if [ "$$stale" -ne 0 ]; then echo "$$stale package pin(s) unresolvable or key(s) changed." >&2; exit 1; fi

.PHONY: list-images
list-images:
	$(guard_namespace)
	echo "=== $(REGISTRY)/$(target_namespace) ==="
	for img in $(IMAGES); do
		pkg="$(PKG_PREFIX)%2F$(target_namespace)%2F$${img}"
		tags=$$(gh api "orgs/$(ORG)/packages/container/$${pkg}/versions" \
			--jq '[.[].metadata.container.tags[] | select(startswith("sha256-") | not)] | sort | join(", ")' 2>/dev/null || true)
		if [ -n "$$tags" ]; then printf '  %-18s %s\n' "$$img" "$$tags"; else printf '  %-18s (none)\n' "$$img"; fi
	done

.PHONY: clean-ghcr-namespace
clean-ghcr-namespace:
	$(guard_namespace)
	# Refuse to bulk-delete promoted images. Quarantine is also protected: it is
	# a documented state carrying signed evidence, not a wastebasket.
	if [ "$(target_namespace)" != "development" ]; then
		echo "error: clean-ghcr-namespace only operates on 'development'." >&2
		echo "       trusted/ and quarantine/ hold signed, referenced artifacts." >&2
		exit 2
	fi
	echo "Cleaning $(REGISTRY)/$(target_namespace)..."
	for img in $(IMAGES); do
		pkg="$(PKG_PREFIX)%2F$(target_namespace)%2F$${img}"
		if gh api "orgs/$(ORG)/packages/container/$${pkg}" --jq '.name' >/dev/null 2>&1; then
			printf '  deleting %s... ' "$(target_namespace)/$${img}"
			gh api -X DELETE "orgs/$(ORG)/packages/container/$${pkg}" >/dev/null 2>&1 && echo done || echo failed
		fi
	done

.PHONY: show-config
show-config:
	echo "ORG        = $(ORG)"
	echo "REPO_NAME  = $(REPO_NAME)"
	echo "REGISTRY   = $(REGISTRY)"
	echo "IMAGES     = $(IMAGES)"
	echo "MIRROR     = $(MIRROR_IMAGES)"
	echo "BUILD      = $(BUILD_IMAGES)"
	echo "PACKAGE    = $(PACKAGE_IMAGES)"
	echo "NATIVE     = $(NATIVE_IMAGES)"

#!/usr/bin/env bash
# Review one leg: verify the build actor's evidence, independently re-derive the
# facts that matter, evaluate the policy per platform, and emit a signed verdict.
#
# The review actor does NOT take the build actor's word for anything material.
# Digests are re-resolved live from GHCR; trust class is re-read from the
# checked-out versions.json, never from the evidence bundle. That is what makes
# downgrading an image's verification require a CODEOWNERS-reviewed commit
# rather than a workflow edit.
#
# A private-source leg (ADR-013) is decided from the checked-out versions.json
# too, never from the evidence: its evidence is pulled by digest from the
# private package, the package must be private NOW, and the verdict uploaded as
# a workflow artifact is redacted (the full one is the attestation).
#
# Required env: LEG SERVICE VARIANT KIND [ARCH] HEAD_SHA PR_NUM
#               BUILD_RUN_ID REVIEW_RUN_ID GITHUB_REPOSITORY
#               COSIGN_PRIVATE_KEY COSIGN_PASSWORD
#               GH_TOKEN (a private-source leg only: the package visibility)
set -euo pipefail

: "${LEG:?}" "${SERVICE:?}" "${VARIANT:?}" "${KIND:?}" "${HEAD_SHA:?}" "${GITHUB_REPOSITORY:?}"
ARCH="${ARCH:-}"
EV=evidence
BUILD_PUB=.github/pdp/public-keys/build.pub

fail() { echo "::error::$*"; exit 1; }
check() { printf '  %-34s %s\n' "$1" "$2"; }

CHECKS='{}'
record() { CHECKS=$(jq -c --arg k "$1" --arg r "$2" --arg d "$3" '. + {($k): {result:$r, detail:$d}}' <<<"$CHECKS"); }

# ===========================================================================
# 0. Public or private source, from the checked-out versions.json (ADR-013).
# ===========================================================================
PRIVATE=$(./scripts/private-source.sh is-private "$SERVICE") || fail "the private declaration of ${SERVICE} does not validate"
EXPECT_NS=development
[[ "$KIND" == "mirror" ]] || EXPECT_NS=$(./scripts/private-source.sh namespace "$SERVICE" development)
EXPECT_REPO="ghcr.io/${GITHUB_REPOSITORY}/${EXPECT_NS}/${SERVICE}"
PACKAGE_VISIBILITY=not-checked
if [[ "$PRIVATE" == true ]]; then
  # Only the pointer may have crossed the public artifact. Anything else there
  # means the private evidence was published; fail rather than review it.
  EXTRA=$(find "$EV" -mindepth 1 ! -name private-evidence.json -printf '%f ' 2>/dev/null || true)
  [[ -z "$EXTRA" ]] || fail "the public evidence artifact of a private leg holds ${EXTRA}; only private-evidence.json may be there"
  ./scripts/private-source.sh visibility "$EXPECT_REPO" || fail "the package ${EXPECT_REPO} is not private"
  PACKAGE_VISIBILITY=private
  PRIVATE_EV=$(mktemp -d)
  ./scripts/private-evidence.sh pull "$EV/private-evidence.json" "$EXPECT_REPO" "$PRIVATE_EV" \
    || fail "could not pull the private evidence of ${LEG}"
  EV="$PRIVATE_EV"
elif [[ -e "$EV/private-evidence.json" ]]; then
  fail "the evidence of ${LEG} is a private-evidence pointer, but versions.json does not declare its source private"
fi

# ===========================================================================
# 1. Evidence integrity, BEFORE reading a single byte of its content.
# ===========================================================================
[[ -f "$EV/checksums.sha256" ]] || fail "evidence bundle has no checksums.sha256"

( cd "$EV" && sha256sum --check --quiet checksums.sha256 ) \
  || fail "checksums.sha256 does not match the evidence bundle"
check "evidence checksums" "OK"

# The checksum file itself, and every blob, must carry the build actor's
# signature. Verifying the manifest before trusting the manifest.
cosign verify-blob --key "$BUILD_PUB" --insecure-ignore-tlog \
  --signature "$EV/checksums.sha256.sig" "$EV/checksums.sha256" >/dev/null 2>&1 \
  || fail "checksums.sha256 signature does not verify against build.pub"

BLOB_COUNT=0
for f in "$EV"/*.json; do
  [[ -f "${f}.sig" ]] || fail "missing signature for $(basename "$f")"
  cosign verify-blob --key "$BUILD_PUB" --insecure-ignore-tlog \
    --signature "${f}.sig" "$f" >/dev/null 2>&1 \
    || fail "signature does not verify for $(basename "$f")"
  BLOB_COUNT=$((BLOB_COUNT + 1))
done
check "blob signatures (${BLOB_COUNT})" "OK"
record evidence_blob_signatures PASS "${BLOB_COUNT} blob(s) verified against build.pub"

# ===========================================================================
# 2. Normalised subject. ONE code path for both tracks: is_index / platforms[]
#    absorbs the shape difference, so nothing below branches on kind except the
#    two genuinely kind-specific assertions.
# ===========================================================================
SUBJ="$EV/subject.json"
S_KIND=$(jq -r '.kind' "$SUBJ")
[[ "$S_KIND" == "$KIND" ]] || fail "subject.json says kind=${S_KIND} but the matrix says ${KIND}"

DEST_REPO=$(jq -r '.subject.repository' "$SUBJ")
DEST_TAG=$(jq -r '.subject.tag' "$SUBJ")
CLAIMED_DIGEST=$(jq -r '.subject.digest' "$SUBJ")
ENFORCEMENT=$(jq -r '.enforcement' "$SUBJ")
CONFIG_USER=$(jq -r '.config_user // ""' "$SUBJ")
LABELS=$(jq -c '.labels // {}' "$SUBJ")
PLATFORMS=$(jq -c '.platforms' "$SUBJ")

# The repository follows from versions.json, not from the evidence: a private
# source must sit in its -private package, and a public one may not.
[[ "$DEST_REPO" == "$EXPECT_REPO" ]] \
  || fail "evidence names ${DEST_REPO}, but versions.json puts ${SERVICE} in ${EXPECT_REPO}"

# Live, independent re-resolve. This is the check the build actor cannot fake.
LIVE_DIGEST=$(regctl manifest head --format '{{.GetDescriptor.Digest}}' "${DEST_REPO}:${DEST_TAG}") \
  || fail "cannot resolve ${DEST_REPO}:${DEST_TAG} from GHCR"
[[ "$LIVE_DIGEST" == "$CLAIMED_DIGEST" ]] \
  || fail "evidence claims ${CLAIMED_DIGEST} but GHCR currently serves ${LIVE_DIGEST}"

# ===========================================================================
# 3. Attestation signatures.
#
# Iterate rather than assume one: --replace is banned repo-wide, so a rerun of
# an unchanged input produces the same content-addressed digest and the
# attestations accumulate. cosign verify-attestation succeeds if ANY attached
# attestation of that type verifies, which is the behaviour we want.
# ===========================================================================
verify_att() {
  cosign verify-attestation --key "$BUILD_PUB" --type "$1" --insecure-ignore-tlog \
    --certificate-identity-regexp='.*' --certificate-oidc-issuer-regexp='.*' \
    "$2" >/dev/null 2>&1
}

verify_att slsaprovenance1 "${DEST_REPO}@${LIVE_DIGEST}" \
  || fail "SLSA provenance attestation does not verify against build.pub"
verify_att https://infrashift.io/attestation/upstream-verification/v1 "${DEST_REPO}@${LIVE_DIGEST}" \
  || fail "upstream-verification attestation does not verify against build.pub"

while read -r child; do
  verify_att spdxjson "${DEST_REPO}@${child}" || fail "SBOM attestation does not verify for ${child}"
  verify_att vuln     "${DEST_REPO}@${child}" || fail "CVE attestation does not verify for ${child}"
done < <(jq -r '.[].child_digest' <<<"$PLATFORMS")
check "build attestations" "OK"
record build_attestations PASS "provenance, upstream-verification and per-platform SBOM/CVE verified"

# ===========================================================================
# 4. Anti-downgrade: trust class comes from the REPO, never the evidence.
# ===========================================================================
IMG=$(jq -ce --arg s "$SERVICE" '.images[$s]' versions.json)
# So does the image kind, which picks the policy track. The matrix kind is the
# job family: build, package (ADR-009) and native (ADR-010) images are all
# "build" legs there, so it only has to be consistent with versions.json,
# never decisive.
REPO_KIND=$(jq -r '.kind' <<<"$IMG")
case "${KIND}/${REPO_KIND}" in
  mirror/mirror|build/build|build/package|build/native) ;;
  *) fail "the matrix runs a ${KIND} leg but versions.json declares kind ${REPO_KIND} for ${SERVICE}" ;;
esac
KIND="$REPO_KIND"
REPO_TRUST=$(jq -r '.upstreamTrust' <<<"$IMG")
EV_TRUST=$(jq -r '.trust_class' "$EV/upstream-verification.json")
[[ "$EV_TRUST" == "$REPO_TRUST" ]] \
  || fail "evidence claims trust_class=${EV_TRUST} but versions.json declares ${REPO_TRUST}"
check "trust class agrees with repo" "$REPO_TRUST"

UV="$EV/upstream-verification.json"
SIG_STATE=$(jq -r '.result' "$UV")
VERIFIED_WITH=$(jq -r '.verified_with // .keyring.path // ""' "$UV")
# The PINNED digest is re-derived here from the checked-out keyring the repo
# declares, never read from the evidence: otherwise the build actor could
# report pinned == fetched for any pair of values. The FETCHED digest is the
# build actor's observation of the vendor endpoint and stays as recorded.
IMG_KEYRING=$(jq -r '.keyring // ""' <<<"$IMG")
KEYRING_PINNED=""
if [[ -n "$IMG_KEYRING" ]]; then
  [[ -f "$IMG_KEYRING" ]] || fail "versions.json declares keyring ${IMG_KEYRING} but it is not in the checkout"
  KEYRING_PINNED=$(sha256sum "$IMG_KEYRING" | cut -d' ' -f1)
fi
KEYRING_FETCHED=$(jq -r '.keyring.fetched_sha256 // ""' "$UV")

# A Notary-signed image must still CARRY its signature after the copy. The
# digest invariant cannot see referrers, so this is checked live on GHCR.
if [[ "$REPO_TRUST" == "notation" ]]; then
  regctl artifact list --format '{{jsonPretty .}}' "${DEST_REPO}@${LIVE_DIGEST}" 2>/dev/null \
    | jq -e '[.descriptors[]?.artifactType] | any(. == "application/vnd.cncf.notary.signature")' >/dev/null \
    || fail "no application/vnd.cncf.notary.signature referrer on ${DEST_REPO}@${LIVE_DIGEST}; the vendor signature did not survive the mirror"
  check "notary signature referrer present on GHCR" "OK"
fi
# A keyless image is re-verified HERE, on the GHCR copy, from the checked-out
# versions.json and keyring -- never from the evidence. The build actor's
# `verified` therefore cannot stand without a signature that really holds for
# the mirrored digest, the pinned root, the issuer and the identity regex.
if [[ "$REPO_TRUST" == "sigstore" ]]; then
  SIG_ISS=$(jq -r '.sigstore.certificateOidcIssuer // ""' <<<"$IMG")
  SIG_ID=$(jq -r '.sigstore.certificateIdentityRegexp // ""' <<<"$IMG")
  [[ -n "$IMG_KEYRING" && -n "$SIG_ISS" && "$SIG_ID" == '^https://'*'$' ]] \
    || fail "trust class sigstore needs keyring, sigstore.certificateOidcIssuer and an anchored sigstore.certificateIdentityRegexp in versions.json"
  TUF_EMPTY=$(mktemp -d)
  # --new-bundle-format: see the sigstore branch of scripts/mirror-leg.sh.
  TUF_ROOT="$TUF_EMPTY" cosign verify --new-bundle-format --trusted-root "$IMG_KEYRING" \
      --certificate-oidc-issuer "$SIG_ISS" --certificate-identity-regexp "$SIG_ID" \
      "${DEST_REPO}@${LIVE_DIGEST}" > /tmp/review-sigstore.out 2>&1 \
    || { rm -rf "$TUF_EMPTY"; fail "the keyless signature does not verify on ${DEST_REPO}@${LIVE_DIGEST}: $(tail -c 300 /tmp/review-sigstore.out | tr '\n' ' ')"; }
  rm -rf "$TUF_EMPTY"
  check "sigstore signature verifies on GHCR" "OK"
fi
ATT_SBOM=$(jq -r '.attestations.sbom // "not-applicable"' "$UV")
ATT_PROV=$(jq -r '.attestations.provenance // "not-applicable"' "$UV")
ATT_VEX=$(jq -r '.attestations.vex // "not-applicable"' "$UV")
record upstream_verification "$(tr '[:lower:]' '[:upper:]' <<<"${SIG_STATE:0:1}")${SIG_STATE:1}" \
  "$(jq -r '.reason' "$UV")"

# ===========================================================================
# 5. Kind-specific integrity blocks for the policy input.
# ===========================================================================
PROV="$EV/provenance.json"
MIRROR_BLOCK='{}'; BUILD_BLOCK='{}'; PACKAGE_BLOCK='{}'; NATIVE_BLOCK='{}'
# Mirror legs have no build provenance mode; build legs set it below from
# versions.json, never from the evidence, and a package leg's mode is
# `package` (ADR-009) and a native leg's `native` (ADR-010), also read from
# versions.json.
DECLARED_MODE=""

if [[ "$KIND" == "mirror" ]]; then
  VAR=$(jq -ce --arg v "$VARIANT" '.variants[$v]' <<<"$IMG")
  PIN=$(jq -r '.digest' <<<"$VAR")
  # Live platform set, re-derived now rather than read from the evidence.
  # scripts/manifest-platforms.sh filters the unknown/unknown attestation
  # manifests of an index and reads a bare single manifest's config os/arch;
  # it exits non-zero rather than yield an empty set.
  LIVE_SHAPE=$(scripts/manifest-platforms.sh "${DEST_REPO}@${LIVE_DIGEST}") \
    || fail "could not derive the live platform set for ${DEST_REPO}@${LIVE_DIGEST}"
  LIVE_PLATFORMS=$(jq -ce '.platforms | unique' <<<"$LIVE_SHAPE") \
    || fail "manifest-platforms.sh returned no platform list for ${DEST_REPO}@${LIVE_DIGEST}"

  MIRROR_BLOCK=$(jq -n \
    --arg pinrepo "$(jq -r '.upstreamRepo' <<<"$IMG")" \
    --arg srcrepo "$(jq -r '.buildDefinition.externalParameters.upstream.uri' "$PROV")" \
    --arg pin "$PIN" \
    --arg srcdig "sha256:$(jq -r '.buildDefinition.externalParameters.upstream.digest.sha256' "$PROV")" \
    --arg tag "$(jq -r '.tag' <<<"$VAR")" \
    --arg track "$(jq -r '.track' <<<"$VAR")" \
    --argjson declared "$(jq -c '.platforms' <<<"$IMG")" \
    --argjson observed "$(jq -c '[.[].platform] | unique' <<<"$PLATFORMS")" \
    --argjson live "$LIVE_PLATFORMS" \
    '{ pinned_source_repo:$pinrepo, source_repo:$srcrepo,
       pinned_digest:$pin, source_digest:$srcdig,
       resolved_tag:$tag, track_constraint:$track,
       declared_platforms:$declared, source_platforms:$observed,
       destination_platforms:$live }')
  check "digest pin (live from GHCR)" "$( [[ "$LIVE_DIGEST" == "$PIN" ]] && echo OK || echo MISMATCH )"
  record digest_pin_match "$( [[ "$LIVE_DIGEST" == "$PIN" ]] && echo PASS || echo FAIL )" \
    "expected ${PIN}, GHCR serves ${LIVE_DIGEST}"
elif [[ "$KIND" == package ]]; then
  # Every pinned_* value comes from the CHECKED-OUT versions.json. The
  # repository file, the key and the installed package set come LIVE from the
  # image on GHCR (scripts/package-observe.sh). Only what `rpm -q` printed
  # during the build -- verified_nevras and signatures -- and the base the
  # build used come from the signed evidence; the policy holds each of them
  # against the pins.
  verify_att https://infrashift.io/attestation/package-verification/v1 "${DEST_REPO}@${LIVE_DIGEST}" \
    || fail "package-verification attestation does not verify against build.pub"
  PV="$EV/package-verification.json"
  [[ -f "$PV" ]] || fail "a package leg must carry package-verification.json"
  BASE_KEY=$(jq -r '.base' <<<"$IMG")
  PKG_REPO_ID=$(jq -r '.packages.repo' <<<"$IMG")
  PKG_REPO=$(jq -c --arg r "$PKG_REPO_ID" --arg a "$ARCH" '.packageRepos[$r][$a] // {}' versions.json)
  # review.yml installs syft. It runs from the default branch (workflow_run),
  # so until the version that does is on main, install the tools.lock pin here
  # with the same installer and version pin the build job uses, into a
  # directory of this job.
  if ! command -v syft >/dev/null 2>&1; then
    TOOLS_BIN="${RUNNER_TEMP:-/tmp}/tsc-review-bin"
    mkdir -p "$TOOLS_BIN"
    BIN="$TOOLS_BIN" ./scripts/install-tools.sh syft >/dev/null || fail "could not install the pinned syft"
    PATH="${TOOLS_BIN}:${PATH}"
  fi
  OBSERVED=$(scripts/package-observe.sh "${DEST_REPO}@${LIVE_DIGEST}" "$PKG_REPO_ID") \
    || fail "could not re-derive the package set of ${DEST_REPO}@${LIVE_DIGEST} from GHCR"
  PACKAGE_BLOCK=$(jq -n \
    --arg pinbaserepo "$(jq -r --arg k "$BASE_KEY" '.bases[$k].image' versions.json)" \
    --arg baserepo "$(jq -r '.buildDefinition.resolvedDependencies[0].uri' "$PROV")" \
    --arg pinbasedig "$(jq -r --arg k "$BASE_KEY" --arg a "$ARCH" '.bases[$k][$a].digest' versions.json)" \
    --arg basedig "sha256:$(jq -r '.buildDefinition.resolvedDependencies[0].digest.sha256' "$PROV")" \
    --argjson repo "$PKG_REPO" \
    --arg pinver "$(jq -r '.packages.version // ""' <<<"$IMG")" \
    --argjson pinned "$(jq -c --arg a "$ARCH" '.packages[$a] // []' <<<"$IMG")" \
    --argjson obs "$OBSERVED" \
    --argjson verified "$(jq -c '.packages.verified_nevras // null' "$PV")" \
    --argjson sigs "$(jq -c '.packages.signatures // null' "$PV")" \
    --argjson performed "$(jq -c '.verification.performed // false' "$PV")" \
    '{ pinned_base_repo:$pinbaserepo, base_image_repo:$baserepo,
       pinned_base_digest:$pinbasedig, base_image_digest:$basedig,
       pinned_repo_url:($repo.baseurl // ""), pinned_key_fingerprint:($repo.signerFingerprint // ""),
       pinned_key_sha256:($repo.signerFileSha256 // ""), pinned_version:$pinver, pinned_nevras:$pinned,
       repo_url:$obs.repo_url, gpgcheck:$obs.gpgcheck, repo_gpgcheck:$obs.repo_gpgcheck,
       key_sha256:$obs.key_sha256, key_fingerprint:$obs.key_fingerprint,
       installed_nevras:$obs.installed_nevras,
       verified_nevras:$verified, signatures:$sigs, verification:{performed:$performed} }')
  PKG_OK=$(jq -r '[.pinned_nevras[] as $n | .installed_nevras | index($n) != null] | all | if . then "PASS" else "FAIL" end' <<<"$PACKAGE_BLOCK")
  check "pinned NEVRAs installed (live)" "$PKG_OK"
  record package_pins_installed "$PKG_OK" "$(jq -r '.pinned_nevras | join(" ")' <<<"$PACKAGE_BLOCK")"
  DECLARED_MODE=package
  check "provenance mode (versions.json)" "$DECLARED_MODE"
elif [[ "$KIND" == native ]]; then
  # Every pinned_* value and the language come from the CHECKED-OUT
  # versions.json. The source, base and builder the build used come from its
  # signed SLSA provenance; the archive check and the binary hash from its
  # signed native-verification.json. The policy holds each against the pins.
  verify_att https://infrashift.io/attestation/native-verification/v1 "${DEST_REPO}@${LIVE_DIGEST}" \
    || fail "native-verification attestation does not verify against build.pub"
  NV="$EV/native-verification.json"
  [[ -f "$NV" ]] || fail "a native leg must carry native-verification.json"
  BASE_KEY=$(jq -r '.base' <<<"$IMG")
  BUILDER_KEY=$(jq -r '.builder' <<<"$IMG")
  NATIVE_LANG=$(jq -r '.native.language // ""' <<<"$IMG")
  if [[ "$NATIVE_LANG" == python ]]; then
  # Language python: the lock is the pinned input. The lock in the CHECKOUT
  # gives the locked set and its sha256; the copy of the lock in the image and
  # the distributions under the venv come LIVE from GHCR; what the venv's
  # interpreter listed during the build comes from the signed evidence.
  if ! command -v syft >/dev/null 2>&1; then
    TOOLS_BIN="${RUNNER_TEMP:-/tmp}/tsc-review-bin"
    mkdir -p "$TOOLS_BIN"
    BIN="$TOOLS_BIN" ./scripts/install-tools.sh syft >/dev/null || fail "could not install the pinned syft"
    PATH="${TOOLS_BIN}:${PATH}"
  fi
  LOCK_PATH=$(jq -r '.native.lock.path // ""' <<<"$IMG")
  [[ "$LOCK_PATH" =~ ^locks/[a-z0-9][a-z0-9._-]*/requirements\.txt$ && -f "$LOCK_PATH" ]] \
    || fail "versions.json declares lock ${LOCK_PATH} but it is not in the checkout"
  CHECKOUT_LOCK_SHA=$(sha256sum "$LOCK_PATH" | cut -d' ' -f1)
  LOCKED=$(./scripts/python-lock.sh "$LOCK_PATH") || LOCKED='[]'
  OBSERVED=$(scripts/native-python-observe.sh "${DEST_REPO}@${LIVE_DIGEST}" "$(jq -r '.native.venv // ""' <<<"$IMG")") \
    || fail "could not re-derive the Python distributions of ${DEST_REPO}@${LIVE_DIGEST} from GHCR"
  NATIVE_BLOCK=$(jq -n \
    --arg pinbaserepo "$(jq -r --arg k "$BASE_KEY" '.bases[$k].image' versions.json)" \
    --arg baserepo "$(jq -r '.buildDefinition.resolvedDependencies[0].uri' "$PROV")" \
    --arg pinbasedig "$(jq -r --arg k "$BASE_KEY" --arg a "$ARCH" '.bases[$k][$a].digest' versions.json)" \
    --arg basedig "sha256:$(jq -r '.buildDefinition.resolvedDependencies[0].digest.sha256' "$PROV")" \
    --arg pinbuilderrepo "$(jq -r --arg k "$BUILDER_KEY" '.bases[$k].image' versions.json)" \
    --arg pinbuilderdig "$(jq -r --arg k "$BUILDER_KEY" --arg a "$ARCH" '.bases[$k][$a].digest' versions.json)" \
    --argjson builder "$(jq -c '[.buildDefinition.resolvedDependencies[] | select(.annotations.role == "builder")] | first // {}' "$PROV")" \
    --argjson nat "$(jq -c '.native' <<<"$IMG")" \
    --arg checkout "$CHECKOUT_LOCK_SHA" --argjson locked "$LOCKED" --argjson obs "$OBSERVED" \
    --slurpfile nv "$NV" \
    '{ pinned_base_repo:$pinbaserepo, base_image_repo:$baserepo,
       pinned_base_digest:$pinbasedig, base_image_digest:$basedig,
       pinned_builder_repo:$pinbuilderrepo, builder_image_repo:($builder.uri // ""),
       pinned_builder_digest:$pinbuilderdig,
       builder_image_digest:(if ($builder.digest.sha256 // "") == "" then "" else "sha256:" + $builder.digest.sha256 end),
       language:"python",
       pinned_source_url:($nat.projectUrl // ""), pinned_version:($nat.version // ""),
       pinned_distribution:(($nat.distribution // "") | ascii_downcase | gsub("[-_.]+"; "-")),
       pinned_lock_sha256:($nat.lock.sha256 // ""), checkout_lock_sha256:$checkout,
       lock_sha256:$obs.lock_sha256,
       locked_distributions:$locked, installed_distributions:$obs.installed_distributions,
       verified_distributions:($nv[0].verified_distributions // null),
       verification:{performed:($nv[0].verification.performed // false)} }')
  LOCK_OK=$(jq -r 'if .lock_sha256 == .pinned_lock_sha256 and .checkout_lock_sha256 == .pinned_lock_sha256 then "PASS" else "FAIL" end' <<<"$NATIVE_BLOCK")
  check "lock sha256 == versions.json pin" "$LOCK_OK"
  record python_lock_match "$LOCK_OK" "$(jq -r '.pinned_lock_sha256' <<<"$NATIVE_BLOCK")"
  SET_OK=$(jq -r 'if (.locked_distributions | sort) == (.installed_distributions | sort) then "PASS" else "FAIL" end' <<<"$NATIVE_BLOCK")
  check "venv == lock (live)" "$SET_OK"
  record python_distributions_match "$SET_OK" "$(jq -r '.locked_distributions | length' <<<"$NATIVE_BLOCK") locked"
  else
  SRC_KEY=$(jq -r '.source' <<<"$IMG")
  SRC=$(jq -c --arg s "$SRC_KEY" '.sources[$s] // {}' versions.json)
  NATIVE_BLOCK=$(jq -n \
    --arg pinbaserepo "$(jq -r --arg k "$BASE_KEY" '.bases[$k].image' versions.json)" \
    --arg baserepo "$(jq -r '.buildDefinition.resolvedDependencies[0].uri' "$PROV")" \
    --arg pinbasedig "$(jq -r --arg k "$BASE_KEY" --arg a "$ARCH" '.bases[$k][$a].digest' versions.json)" \
    --arg basedig "sha256:$(jq -r '.buildDefinition.resolvedDependencies[0].digest.sha256' "$PROV")" \
    --arg pinbuilderrepo "$(jq -r --arg k "$BUILDER_KEY" '.bases[$k].image' versions.json)" \
    --arg pinbuilderdig "$(jq -r --arg k "$BUILDER_KEY" --arg a "$ARCH" '.bases[$k][$a].digest' versions.json)" \
    --argjson builder "$(jq -c '[.buildDefinition.resolvedDependencies[] | select(.annotations.role == "builder")] | first // {}' "$PROV")" \
    --arg lang "$(jq -r '.native.language // ""' <<<"$IMG")" \
    --argjson src "$SRC" \
    --arg ref "$(jq -r '.buildDefinition.externalParameters.source.digest.gitCommit // ""' "$PROV")" \
    --arg url "$(jq -r '.buildDefinition.externalParameters.source.uri // "" | ltrimstr("git+")' "$PROV")" \
    --slurpfile nv "$NV" \
    '{ pinned_base_repo:$pinbaserepo, base_image_repo:$baserepo,
       pinned_base_digest:$pinbasedig, base_image_digest:$basedig,
       pinned_builder_repo:$pinbuilderrepo, builder_image_repo:($builder.uri // ""),
       pinned_builder_digest:$pinbuilderdig,
       builder_image_digest:(if ($builder.digest.sha256 // "") == "" then "" else "sha256:" + $builder.digest.sha256 end),
       language:$lang,
       pinned_source_ref:($src.commit // ""), source_revision:$ref,
       pinned_source_url:($src.url // ""), source_url:$url,
       pinned_version:($src.ref // ""),
       pinned_archive_url:($src.archive.url // ""), pinned_archive_sha256:($src.archive.sha256 // ""),
       archive_url:($nv[0].archive.url // ""), archive_sha256:($nv[0].archive.sha256 // ""),
       archive_tree_match:($nv[0].archive.tree_match // false),
       from_source_sha256:($nv[0].builtFromSource.sha256 // ""),
       verification:{performed:($nv[0].verification.performed // false)} }')
  SRC_OK=$([[ "$(jq -r '.source_revision' <<<"$NATIVE_BLOCK")" == "$(jq -r '.pinned_source_ref' <<<"$NATIVE_BLOCK")" ]] && echo PASS || echo FAIL)
  check "source commit == versions.json pin" "$SRC_OK"
  record source_pin_match "$SRC_OK" "pinned $(jq -r '.pinned_source_ref' <<<"$NATIVE_BLOCK")"
  ARC_OK=$(jq -r 'if .archive_sha256 == .pinned_archive_sha256 and .archive_tree_match == true then "PASS" else "FAIL" end' <<<"$NATIVE_BLOCK")
  check "release archive == commit tree" "$ARC_OK"
  record source_archive_match "$ARC_OK" "$(jq -r '.pinned_archive_url + " sha256 " + .pinned_archive_sha256' <<<"$NATIVE_BLOCK")"
  fi
  DECLARED_MODE=native
  check "provenance mode (versions.json)" "$DECLARED_MODE"
elif [[ "$KIND" == build ]]; then
  SRC_KEY=$(jq -r '.source' <<<"$IMG")
  REPO_KEY=$(jq -r '.repo // empty' <<<"$IMG")
  if [[ -n "$REPO_KEY" ]]; then
    PINNED_REF=$(jq -r --arg s "$SRC_KEY" --arg r "$REPO_KEY" '.sources[$s].repos[$r].commit' versions.json)
    PINNED_URL=$(jq -r --arg s "$SRC_KEY" --arg r "$REPO_KEY" '.sources[$s].repos[$r].url // ""' versions.json)
  else
    PINNED_REF=$(jq -r --arg s "$SRC_KEY" '.sources[$s].commit' versions.json)
    PINNED_URL=$(jq -r --arg s "$SRC_KEY" '.sources[$s].url // ""' versions.json)
  fi
  # First-party mode (ADR-008). declared, crosscheck_pinned, reason and
  # source_url come from the CHECKED-OUT versions.json -- the build actor
  # cannot grant itself the mode. evidence_mode and built_source_url are what
  # the build actor REPORTS it did; the policy requires them to agree.
  # Raw facts only: the PDP decides, this script does not.
  FIRST_PARTY=$(jq -c \
    --arg url "$PINNED_URL" \
    --arg built "$(jq -r '.buildDefinition.externalParameters.source.uri // "" | ltrimstr("git+")' "$PROV")" \
    --arg evmode "$(jq -r '.mode // "<absent>"' "$EV/crosscheck.json")" \
    '{ declared: (.firstParty | if type == "object" then .noVendorBinary == true else false end),
       crosscheck_pinned: has("crosscheck"),
       reason: (.firstParty | if type == "object" then (.reason // "") else "" end),
       source_url: $url, built_source_url: $built, evidence_mode: $evmode }' <<<"$IMG")
  DECLARED_MODE=$(jq -r 'if .declared then "first-party" else "vendor-crosscheck" end' <<<"$FIRST_PARTY")
  BASE_KEY=$(jq -r '.base' <<<"$IMG")
  BUILD_BLOCK=$(jq -n \
    --arg pinbaserepo "$(jq -r --arg k "$BASE_KEY" '.bases[$k].image' versions.json)" \
    --arg baserepo "$(jq -r '.buildDefinition.resolvedDependencies[0].uri' "$PROV")" \
    --arg pinbasedig "$(jq -r --arg k "$BASE_KEY" --arg a "$ARCH" '.bases[$k][$a].digest' versions.json)" \
    --arg basedig "sha256:$(jq -r '.buildDefinition.resolvedDependencies[0].digest.sha256' "$PROV")" \
    --arg pinref "$PINNED_REF" \
    --arg ref "$(jq -r '.buildDefinition.externalParameters.source.digest.gitCommit' "$PROV")" \
    --arg pinxc "$(jq -r --arg a "$ARCH" '.crosscheck[$a].digest // "<pin-absent>"' <<<"$IMG")" \
    --argjson dp "$(jq -c 'if .mode == "first-party"
                           then {performed:false,
                                 from_source_sha256:.builtFromSource.sha256}
                           else {performed:true,
                                 from_source_sha256:.builtFromSource.sha256,
                                 official_image_sha256:.upstreamReference.sha256,
                                 official_image_digest:.upstreamReference.digest,
                                 reproducibility_tier:.comparison.reproducibilityTier} end' "$EV/crosscheck.json")" \
    --argjson fp "$FIRST_PARTY" \
    '{ pinned_base_repo:$pinbaserepo, base_image_repo:$baserepo,
       pinned_base_digest:$pinbasedig, base_image_digest:$basedig,
       pinned_source_ref:$pinref, source_revision:$ref,
       pinned_crosscheck_digest:$pinxc, dual_provenance:$dp,
       first_party:$fp }')
  SRC_OK=$([[ "$(jq -r '.source_revision' <<<"$BUILD_BLOCK")" == "$PINNED_REF" ]] && echo PASS || echo FAIL)
  check "source commit == versions.json pin" "$SRC_OK"
  record source_pin_match "$SRC_OK" "pinned ${PINNED_REF}"
  check "provenance mode (versions.json)" "$DECLARED_MODE"
else
  fail "unknown kind ${KIND}"
fi

# Credential-shaped keys in anything we publish.
PUB_KEYS=$(jq -c '[paths(scalars) | map(tostring) | join(".")] | map({key:., value:true}) | from_entries' "$PROV" 2>/dev/null || echo '{}')

# ===========================================================================
# 6. Policy evaluation, ONE call per platform. Leg verdict = AND.
# ===========================================================================
EVALUATED_AT="${EVALUATED_AT:-$(date -u +'%Y-%m-%dT%H:%M:%SZ')}"
PER_PLATFORM='{}'
# Both axes start CLOSED and are opened only by evidence. The verdict is
# whether the pipeline red-lights; the namespace is where the image goes.
# `observe` makes a leg with violations ALLOW while the policy still routes it
# to quarantine, so they are computed separately. A leg with no platforms
# would run this loop zero times and must not be signed PASS/trusted.
[[ "$(jq 'length' <<<"$PLATFORMS")" -gt 0 ]] || fail "subject.json carries no platforms; nothing to evaluate"
DECISIONS=0
ANY_DENY=0
ANY_QUARANTINE=0
ALL_WAIVED='[]'
ALL_VIOLATIONS='[]'

while read -r slug cve_file; do
  # The policy classifies; the input must therefore carry EVERY Critical and
  # High unfiltered. INPUT_FINDINGS_INCONSISTENT catches a pre-filtered list.
  FINDINGS=$(jq -c '[ .matches[]?
    | select(.vulnerability.severity == "Critical" or .vulnerability.severity == "High")
    | { id: .vulnerability.id, severity: .vulnerability.severity,
        fix_state: (.vulnerability.fix.state // "unknown"),
        package: .artifact.name, version: .artifact.version } ]' "$EV/$cve_file")

  counts() { jq --arg s "$1" '[.matches[]? | select(.vulnerability.severity == $s)] | length' "$EV/$cve_file"; }
  fixable() { jq --arg s "$1" '[.matches[]? | select(.vulnerability.severity == $s and .vulnerability.fix.state == "fixed")] | length' "$EV/$cve_file"; }

  jq -n \
    --arg track "$KIND" --arg now "$EVALUATED_AT" \
    --arg key "$SERVICE" --arg var "$VARIANT" --arg enf "$ENFORCEMENT" \
    --arg drepo "$DEST_REPO" --arg ddig "$LIVE_DIGEST" --arg cu "$CONFIG_USER" \
    --argjson labels "$LABELS" --arg ikr "$IMG_KEYRING" \
    --arg tc "$REPO_TRUST" --arg sig "$SIG_STATE" --arg vw "$VERIFIED_WITH" \
    --arg kp "$KEYRING_PINNED" --arg kf "$KEYRING_FETCHED" \
    --arg asbom "$ATT_SBOM" --arg aprov "$ATT_PROV" --arg avex "$ATT_VEX" \
    --argjson mirror "$MIRROR_BLOCK" --argjson build "$BUILD_BLOCK" --argjson package "$PACKAGE_BLOCK" \
    --argjson native "$NATIVE_BLOCK" \
    --argjson findings "$FINDINGS" \
    --argjson c "$(counts Critical)" --argjson h "$(counts High)" \
    --argjson m "$(counts Medium)" --argjson l "$(counts Low)" \
    --argjson fc "$(fixable Critical)" --argjson fh "$(fixable High)" \
    --argjson pubkeys "$PUB_KEYS" \
    --argjson priv "$PRIVATE" --arg pvis "$PACKAGE_VISIBILITY" \
    '{ track: $track, evaluated_at: $now,
       image: ({ key:$key, variant:$var, enforcement:$enf,
                 destination_repo:$drepo, destination_digest:$ddig,
                 config_user:$cu, labels:$labels,
                 private_source:$priv, package_visibility:$pvis }
               + (if $ikr != "" then {keyring:$ikr} else {} end)),
       upstream: ({ trust_class:$tc, signature:$sig, verified_with:$vw,
                    keyring_pinned_sha256:$kp, keyring_fetched_sha256:$kf }
                  | with_entries(select(.value != ""))
                  | . + { attestations: { sbom:$asbom, provenance:$aprov, vex:$avex } }),
       mirror: $mirror, build: $build, package: $package, native: $native,
       scan_results: { critical_count:$c, high_count:$h, medium_count:$m, low_count:$l,
                       fixable_critical_count:$fc, fixable_high_count:$fh,
                       findings:$findings },
       published_attestation_keys: $pubkeys }' > "/tmp/opa-input-${slug}.json"

  opa eval --data .github/pdp/policies.rego --data .github/pdp/exceptions.yaml \
    --input "/tmp/opa-input-${slug}.json" --format json 'data.tsc.pdp.decision' \
  | jq -e '.result[0].expressions[0].value' > "/tmp/decision-${slug}.json" \
  || fail "policy did not evaluate for ${slug} (a null/false result is a hard failure, never a pass)"

  ALLOW=$(jq -r '.allow' "/tmp/decision-${slug}.json")
  [[ "$ALLOW" == "true" ]] || ANY_DENY=1
  NS=$(jq -r '.namespace // "quarantine"' "/tmp/decision-${slug}.json")
  [[ "$NS" == "trusted" ]] || ANY_QUARANTINE=1
  DECISIONS=$((DECISIONS + 1))

  PER_PLATFORM=$(jq -c --arg s "$slug" --slurpfile d "/tmp/decision-${slug}.json" \
    '. + {($s): {allow:$d[0].allow, namespace:$d[0].namespace, counts:$d[0].counts,
                 violations:$d[0].violations, warnings:$d[0].warnings,
                 findings:$d[0].findings, observations:$d[0].observations}}' <<<"$PER_PLATFORM")
  ALL_WAIVED=$(jq -c --slurpfile d "/tmp/decision-${slug}.json" '. + $d[0].waived' <<<"$ALL_WAIVED")
  ALL_VIOLATIONS=$(jq -c --slurpfile d "/tmp/decision-${slug}.json" '. + $d[0].violations' <<<"$ALL_VIOLATIONS")

  printf '  %-18s allow=%-5s blocking=%s waived=%s recorded=%s\n' "$slug" "$ALLOW" \
    "$(jq -r '.counts.blocking' "/tmp/decision-${slug}.json")" \
    "$(jq -r '.counts.waived'   "/tmp/decision-${slug}.json")" \
    "$(jq -r '.counts.recorded' "/tmp/decision-${slug}.json")"
done < <(jq -r '.[] | "\(.slug) \(.cve)"' <<<"$PLATFORMS")

[[ "$DECISIONS" -eq "$(jq 'length' <<<"$PLATFORMS")" ]] \
  || fail "evaluated ${DECISIONS} decision(s) for $(jq 'length' <<<"$PLATFORMS") platform(s)"
LEG_VERDICT=FAIL; LEG_NAMESPACE=quarantine
[[ "$ANY_DENY" -eq 0 ]] && LEG_VERDICT=PASS
[[ "$ANY_DENY" -eq 0 && "$ANY_QUARANTINE" -eq 0 ]] && LEG_NAMESPACE=trusted
record cve_policy "$LEG_VERDICT" "evaluated ${DECISIONS} platform(s) against data.tsc.pdp.decision; namespace ${LEG_NAMESPACE}"

# ===========================================================================
# 7. The signed verdict.
# ===========================================================================
jq -n \
  --arg leg "$LEG" --arg svc "$SERVICE" --arg var "$VARIANT" --arg kind "$KIND" \
  --arg repo "$DEST_REPO" --arg tag "$DEST_TAG" --arg dig "$LIVE_DIGEST" \
  --arg verdict "$LEG_VERDICT" --arg ns "$LEG_NAMESPACE" --arg tc "$REPO_TRUST" --arg enf "$ENFORCEMENT" \
  --arg pmode "$DECLARED_MODE" \
  --arg now "$EVALUATED_AT" --arg head "$HEAD_SHA" --arg pr "${PR_NUM:-}" \
  --arg brun "${BUILD_RUN_ID:-}" --arg rrun "${REVIEW_RUN_ID:-}" \
  --argjson platforms "$PLATFORMS" --argjson checks "$CHECKS" \
  --argjson perplat "$PER_PLATFORM" --argjson waived "$ALL_WAIVED" \
  '{ metadata: { timestamp:$now, evaluatedAt:$now, reviewer:"review-actor",
                 reviewRunId:$rrun, buildRunId:$brun, pullRequest:$pr, commitSha:$head },
     subject: ({ leg:$leg, service:$svc, variant:$var, kind:$kind, trustClass:$tc,
                 enforcement:$enf, repository:$repo, tag:$tag, digest:$dig,
                 platforms:$platforms }
               + (if $pmode != "" then {provenanceMode:$pmode} else {} end)),
     checks: $checks,
     cve_policy: { result:$verdict, policy:"data.tsc.pdp.decision",
                   per_platform:$perplat, exceptions_applied:$waived },
     verdict: $verdict, namespace: $ns }' > review-verdict-full.json

# Attached to the image so release.yml reads the verdict from a SIGNED
# attestation, never from a mutable artifact.
cosign attest --yes --tlog-upload=false --key env://COSIGN_PRIVATE_KEY \
  --type https://infrashift.io/attestation/review/v1 \
  --predicate review-verdict-full.json "${DEST_REPO}@${LIVE_DIGEST}" >/dev/null

# The workflow artifact of a public repository is public. A private leg uploads
# a redacted verdict: outcome and counts, no CVE, package or hash (ADR-013).
if [[ "$PRIVATE" == true ]]; then
  ./scripts/private-source.sh visibility "$DEST_REPO" \
    || fail "the package ${DEST_REPO} is no longer private after the review attestation"
  ./scripts/private-evidence.sh redact review-verdict-full.json > review-verdict.json \
    || fail "could not redact the verdict of ${LEG}"
  rm -rf "$EV"
else
  cp review-verdict-full.json review-verdict.json
fi
rm -f review-verdict-full.json

cosign sign-blob --yes --tlog-upload=false --key env://COSIGN_PRIVATE_KEY \
  --output-signature review-verdict.json.sig review-verdict.json >/dev/null

echo "verdict: ${LEG_VERDICT} namespace: ${LEG_NAMESPACE} for ${LEG}"
[[ "$LEG_NAMESPACE" == "trusted" ]] || echo "::warning::${LEG} will be promoted to quarantine, not trusted (verdict ${LEG_VERDICT})"

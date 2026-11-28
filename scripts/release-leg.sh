#!/usr/bin/env bash
# Promote one reviewed leg from development/ into trusted/ or quarantine/.
#
# The verdict is read from the SIGNED review attestation on the image, never
# from a workflow artifact: an artifact is mutable by anyone who can re-run a
# job, an attestation is not.
#
# A private-source image (ADR-013) is promoted from development-private/ into
# trusted-private/ or quarantine-private/, only when GHCR reports the
# destination package private, and its keyless pass is a plain signature: the
# release predicate (waivers, verification result) is not written to the
# public Rekor log.
#
# Required env: LEG SERVICE VARIANT KIND [ARCH] PR_NUM HEAD_SHA SHORT_SHA
#               DATE_TAG GITHUB_REPOSITORY COSIGN_PRIVATE_KEY COSIGN_PASSWORD
#               GH_TOKEN (a private-source leg only: the package visibility)
set -euo pipefail

: "${LEG:?}" "${SERVICE:?}" "${VARIANT:?}" "${KIND:?}" "${PR_NUM:?}" \
  "${HEAD_SHA:?}" "${SHORT_SHA:?}" "${DATE_TAG:?}" "${GITHUB_REPOSITORY:?}"
ARCH="${ARCH:-}"

REVIEW_PUB=.github/pdp/public-keys/review.pub
fail() { echo "::error::$*"; exit 1; }

IMG=$(jq -ce --arg s "$SERVICE" '.images[$s]' versions.json)
# Public or private source, from the checked-out versions.json only.
PRIVATE=false
if [[ "$(jq -r '.kind' <<<"$IMG")" != mirror ]]; then
  PRIVATE=$(./scripts/private-source.sh is-private "$SERVICE") || fail "the private declaration of ${SERVICE} does not validate"
fi
ns_for() { if [[ "$PRIVATE" == true ]]; then echo "${1}-private"; else echo "$1"; fi; }
DEV_REPO="ghcr.io/${GITHUB_REPOSITORY}/$(ns_for development)/${SERVICE}"

# The kind comes from versions.json and must agree with the matrix: it decides
# which tag the development image carries.
# The matrix kind is the job family; a package (ADR-009) or native (ADR-010)
# image is a "build" leg.
REPO_KIND=$(jq -r '.kind' <<<"$IMG")
case "${KIND}/${REPO_KIND}" in
  mirror/mirror|build/build|build/package|build/native) KIND="$REPO_KIND" ;;
  *) fail "the matrix runs a ${KIND} leg but versions.json declares kind ${REPO_KIND} for ${SERVICE}" ;;
esac

if [[ "$KIND" == "mirror" ]]; then
  UPSTREAM_TAG=$(jq -r --arg v "$VARIANT" '.variants[$v].tag' <<<"$IMG")
  DEV_TAG="pr-${PR_NUM}-${UPSTREAM_TAG}"
  BASE_TAG="$UPSTREAM_TAG"
elif [[ "$KIND" == "build" || "$KIND" == "package" || "$KIND" == "native" ]]; then
  # A build or native image is versioned by its source ref, a package image by
  # the upstream version that every pinned NEVRA carries (packages.version).
  if [[ "$KIND" == "native" && "$(jq -r '.native.language' <<<"$IMG")" == "python" ]]; then
    # A native python image (ADR-010) has no source; its version is the
    # locked release of native.distribution.
    VERSION=$(jq -r '.native.version' <<<"$IMG")
  elif [[ "$KIND" == "build" || "$KIND" == "native" ]]; then
    SRC_KEY=$(jq -r '.source' <<<"$IMG")
    VERSION=$(jq -r --arg s "$SRC_KEY" '.sources[$s].ref' versions.json)
  else
    VERSION=$(jq -r '.packages.version' <<<"$IMG")
  fi
  [[ "$VERSION" =~ ^[A-Za-z0-9_][A-Za-z0-9._-]*$ ]] || fail "version '${VERSION}' of ${SERVICE} is not a valid tag"
  DEV_TAG="pr-${PR_NUM}-${VERSION}-${ARCH}"
  BASE_TAG="$VERSION"
else
  fail "unknown kind ${KIND}"
fi

DEV_DIGEST=$(regctl manifest head --format '{{.GetDescriptor.Digest}}' "${DEV_REPO}:${DEV_TAG}") \
  || fail "cannot resolve ${DEV_REPO}:${DEV_TAG}"

# ===========================================================================
# 1. Verdict, from the signed attestation.
# ===========================================================================
PAYLOAD=$(cosign verify-attestation \
  --key "$REVIEW_PUB" \
  --type https://infrashift.io/attestation/review/v1 \
  --insecure-ignore-tlog \
  --certificate-identity-regexp='.*' --certificate-oidc-issuer-regexp='.*' \
  "${DEV_REPO}@${DEV_DIGEST}" 2>/dev/null) \
  || fail "no verifiable review attestation on ${DEV_REPO}@${DEV_DIGEST}"

# cosign emits one JSON object per attestation; --replace is banned repo-wide so
# reruns accumulate. Take the newest by evaluatedAt rather than assuming one.
PRED=$(jq -s -r '[ .[] | .payload | @base64d | fromjson | .predicate ]
                 | sort_by(.metadata.evaluatedAt) | last' <<<"$PAYLOAD")
[[ -n "$PRED" && "$PRED" != "null" ]] || fail "could not decode the review predicate"

VERDICT=$(jq -r '.verdict' <<<"$PRED")
# The namespace is signed alongside the verdict and is the routing decision.
# `observe` produces verdict PASS with namespace quarantine on purpose; routing
# on the verdict alone would promote a policy-violating image into trusted/.
# Absent or unrecognised denies: only the literal "trusted" promotes.
#
# Verdicts signed before the top-level field existed still carry the policy's
# per-platform namespace under cve_policy.per_platform; fold those the same
# way review-leg.sh does (every platform trusted, or quarantine). A verdict
# with neither is refused.
VERDICT_NS=$(jq -r '
  .namespace
  // (if ((.cve_policy.per_platform // {}) | length) > 0
      then (if ([.cve_policy.per_platform[].namespace] | all(. == "trusted")) then "trusted" else "quarantine" end)
      else "<absent>" end)' <<<"$PRED")
VERDICT_COMMIT=$(jq -r '.metadata.commitSha' <<<"$PRED")
VERDICT_LEG=$(jq -r '.subject.leg' <<<"$PRED")

# Freshness. A verdict issued against a different commit is a verdict about
# different bits, however recent it looks.
[[ "$VERDICT_COMMIT" == "$HEAD_SHA" ]] \
  || fail "stale review: verdict is for ${VERDICT_COMMIT}, this release is for ${HEAD_SHA}"
[[ "$VERDICT_LEG" == "$LEG" ]] \
  || fail "verdict is for leg ${VERDICT_LEG}, expected ${LEG}"

case "$VERDICT_NS" in
  trusted|quarantine) ;;
  *) fail "review verdict carries namespace ${VERDICT_NS} and no per-platform namespaces; expected trusted or quarantine. Re-push the branch so build and review run with the current scripts." ;;
esac
echo "verdict=${VERDICT} namespace=${VERDICT_NS} for ${LEG} @ ${DEV_DIGEST}"

# ===========================================================================
# 2. Destination.
#
# Quarantine gets ONLY the commit-suffixed immutable tag. The bare
# upstream-shaped tag exists exclusively under trusted/, so a registry-mirror
# typo or a copy-paste cannot silently resolve to a quarantined image -- using
# one requires naming the exact commit, which is the deliberate act that should
# be required.
# ===========================================================================
if [[ "$VERDICT" == "PASS" && "$VERDICT_NS" == "trusted" ]]; then
  NAMESPACE=trusted
  if [[ "$KIND" == "mirror" ]]; then
    TAGS=("$BASE_TAG" "${BASE_TAG}-${SHORT_SHA}" "${BASE_TAG}-${DATE_TAG}")
  else
    # Per-arch only here; the manifest job assembles the lists after every arch
    # for this service has landed in trusted/.
    TAGS=("${BASE_TAG}-${SHORT_SHA}-${ARCH}")
  fi
else
  NAMESPACE=quarantine
  if [[ "$KIND" == "mirror" ]]; then
    TAGS=("${BASE_TAG}-${SHORT_SHA}")
  else
    TAGS=("${BASE_TAG}-${SHORT_SHA}-${ARCH}")
  fi
fi
DEST_REPO="ghcr.io/${GITHUB_REPOSITORY}/$(ns_for "$NAMESPACE")/${SERVICE}"
if [[ "$PRIVATE" == true ]]; then
  ./scripts/private-source.sh visibility "$DEST_REPO" || fail "refusing to promote ${SERVICE} into ${DEST_REPO}"
fi

# ===========================================================================
# 3. Promote. NEVER rebuild.
#
# regctl, not `cosign copy`: cosign copy understands only cosign's own legacy
# sha256-<digest>.sig/.att tags, so it would silently drop the DHI attestations
# that arrived as OCI referrers -- losing the single thing the mirror track
# exists to preserve.
# ===========================================================================
for t in "${TAGS[@]}"; do
  regctl image copy "${DEV_REPO}@${DEV_DIGEST}" "${DEST_REPO}:${t}" \
    --referrers --referrers-src "$DEV_REPO" --referrers-tgt "$DEST_REPO" \
    --digest-tags --force-recursive
  echo "  -> ${DEST_REPO}:${t}"
done

# Third and final assertion of the invariant that defines this repo.
PROMOTED=$(regctl manifest head --format '{{.GetDescriptor.Digest}}' "${DEST_REPO}:${TAGS[0]}")
[[ "$PROMOTED" == "$DEV_DIGEST" ]] \
  || fail "promotion altered the digest: ${DEV_DIGEST} -> ${PROMOTED}"

# ===========================================================================
# 4. Release attestation, DUAL-SIGNED.
#
# Pass 1 keyed with tlog off: the sovereign signature, which leaks nothing about
# our release cadence to a public log.
# Pass 2 keyless with tlog on: public Sigstore/Rekor transparency, so a third
# party can independently confirm this release happened.
#
# The predicate permanently records what was waived to get here, so a promoted
# image carries its own exception history. For a build leg it also carries the
# provenance mode the review actor read from versions.json: a first-party image
# (ADR-008) says in its release attestation that no vendor binary was compared.
# ===========================================================================
jq -n \
  --arg leg "$LEG" --arg svc "$SERVICE" --arg var "$VARIANT" --arg kind "$KIND" \
  --arg ns "$NAMESPACE" --arg verdict "$VERDICT" \
  --arg repo "$DEST_REPO" --arg dig "$PROMOTED" \
  --arg devrepo "$DEV_REPO" --arg devtag "$DEV_TAG" \
  --arg head "$HEAD_SHA" --arg pr "$PR_NUM" --arg short "$SHORT_SHA" \
  --arg now "$(date -u +'%Y-%m-%dT%H:%M:%SZ')" \
  --argjson tags "$(printf '%s\n' "${TAGS[@]}" | jq -R -s -c 'split("\n")|map(select(length>0))')" \
  --argjson upstream "$(jq -c '.subject | {trustClass} + (if .provenanceMode then {provenanceMode} else {} end)' <<<"$PRED")" \
  --argjson uv "$(jq -c '.checks.upstream_verification // {}' <<<"$PRED")" \
  --argjson waived "$(jq -c '.cve_policy.exceptions_applied // []' <<<"$PRED")" \
  '{ metadata: { timestamp:$now, releaser:"release-actor",
                 pullRequest:$pr, commitSha:$head, shortSha:$short },
     subject: { leg:$leg, service:$svc, variant:$var, kind:$kind,
                namespace:$ns, repository:$repo, digest:$dig, tags:$tags },
     promotion: { from: ($devrepo + ":" + $devtag), rebuilt:false, tool:"regctl",
                  digestPreserved:true,
                  assertion:"promoted.digest == development.digest" },
     upstream: ($upstream + {verification:$uv}),
     cve_policy: { verdict:$verdict, exceptions_applied:$waived },
     verdict: $verdict }' > release-attestation.json

echo "Pass 1: sovereign keyed signature (tlog off)"
cosign attest --yes --tlog-upload=false --key env://COSIGN_PRIVATE_KEY \
  --type https://infrashift.io/attestation/release/v1 \
  --predicate release-attestation.json "${DEST_REPO}@${PROMOTED}" >/dev/null

if [[ "$PRIVATE" == true ]]; then
  # Rekor stores an in-toto attestation with its predicate, and the log is
  # public. For a private image, record only that the release workflow signed
  # this digest: a hashedrekord entry carries the certificate and a hash, not
  # the predicate (ADR-013).
  echo "Pass 2: keyless OIDC signature, no predicate (tlog on -> Rekor; private source)"
  cosign sign --yes "${DEST_REPO}@${PROMOTED}" >/dev/null
  ./scripts/private-source.sh visibility "$DEST_REPO" \
    || fail "the package ${DEST_REPO} is no longer private after the promotion. Make it private or delete the version now."
else
echo "Pass 2: keyless OIDC signature (tlog on -> Rekor)"
cosign attest --yes \
  --type https://infrashift.io/attestation/release/v1 \
  --predicate release-attestation.json "${DEST_REPO}@${PROMOTED}" >/dev/null
fi

jq -n --arg leg "$LEG" --arg svc "$SERVICE" --arg kind "$KIND" --arg arch "$ARCH" \
      --arg ns "$NAMESPACE" --arg verdict "$VERDICT" --arg repo "$DEST_REPO" \
      --arg dig "$PROMOTED" --arg pr "$PR_NUM" \
      --argjson tags "$(printf '%s\n' "${TAGS[@]}" | jq -R -s -c 'split("\n")|map(select(length>0))')" \
  '{leg:$leg, service:$svc, kind:$kind, arch:$arch, namespace:$ns,
    verdict:$verdict, repository:$repo, digest:$dig, tags:$tags, pullRequest:$pr}' \
  > release-result.json

echo "OK: ${LEG} -> ${NAMESPACE} (${VERDICT})"

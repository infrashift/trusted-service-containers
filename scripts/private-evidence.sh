#!/usr/bin/env bash
# Keep the evidence of a PRIVATE leg (ADR-013) out of the public repository.
#
# This repository is public, so its workflow artifacts, logs and pull request
# comments are public. The evidence of a private-source image (its SBOM, its
# CVE findings, its provenance and binary hashes) goes instead into the
# private GHCR package of the image, as one OCI artifact; the workflow
# artifact carries only a pointer to it. The review actor pulls it by digest
# and verifies every file against build.pub exactly as it verifies a public
# leg's evidence. The verdict the review uploads is redacted the same way.
#
# Usage:
#   private-evidence.sh push    <evidence-dir> <repository> <tag>
#       Packs every regular file of <evidence-dir> into one tar.gz artifact,
#       pushes it to <repository>:<tag>, and prints the pointer JSON.
#   private-evidence.sh pull    <pointer.json> <expected-repository> <dest-dir>
#       Pulls the artifact the pointer names BY DIGEST, refuses a pointer to
#       any other repository, and unpacks plain files only into <dest-dir>.
#   private-evidence.sh redact  <review-verdict.json>
#       Prints the verdict without CVE identifiers, package names, messages,
#       observations and waivers: the leg, kind, verdict, namespace and the
#       counts stay, so the public summary still shows the outcome.
#
# <repository> may be any regctl reference, including ocidir://<path> (the
# tests use that); build-leg.sh and review-leg.sh pass a GHCR -private one.
set -euo pipefail

CMD="${1:?usage: private-evidence.sh push|pull|redact ...}"
shift

ARTIFACT_TYPE=application/vnd.infrashift.evidence.v1
LAYER_TYPE=application/vnd.infrashift.evidence.v1.tar+gzip
NAME_RE='^[A-Za-z0-9][A-Za-z0-9._-]*$'

fail() { echo "::error::private-evidence: $*" >&2; exit 1; }

push() {
  local dir="$1" repo="$2" tag="$3" tmp files dig
  [[ -d "$dir" ]] || fail "${dir} is not a directory"
  [[ "$tag" =~ ^[A-Za-z0-9_][A-Za-z0-9._-]{0,127}$ ]] || fail "'${tag}' is not a valid tag"
  mapfile -t files < <(cd "$dir" && find . -maxdepth 1 -type f -printf '%f\n' | LC_ALL=C sort)
  [[ ${#files[@]} -gt 0 ]] || fail "${dir} holds no evidence"
  for f in "${files[@]}"; do
    [[ "$f" =~ $NAME_RE ]] || fail "evidence file name '${f}' is not a plain name"
  done
  tmp=$(mktemp -d)
  tar -C "$dir" --owner=0 --group=0 --numeric-owner --mtime='1970-01-01' \
      -czf "${tmp}/evidence.tar.gz" "${files[@]}"
  regctl artifact put --artifact-type "$ARTIFACT_TYPE" \
    --file "${tmp}/evidence.tar.gz" --file-media-type "$LAYER_TYPE" \
    "${repo}:${tag}" >/dev/null
  dig=$(regctl manifest head --format '{{.GetDescriptor.Digest}}' "${repo}:${tag}")
  rm -rf "$tmp"
  [[ "$dig" =~ ^sha256:[a-f0-9]{64}$ ]] || fail "could not read back the digest of ${repo}:${tag}"
  jq -n --arg r "$repo" --arg t "$tag" --arg d "$dig" --arg at "$ARTIFACT_TYPE" \
        --argjson f "$(printf '%s\n' "${files[@]}" | jq -R -s -c 'split("\n") | map(select(length > 0))')" \
    '{schema: "https://infrashift.io/evidence-pointer/v1", artifactType: $at,
      repository: $r, tag: $t, digest: $d, files: $f}'
}

pull() {
  local ptr="$1" want="$2" dest="$3" repo dig tmp
  [[ -f "$ptr" ]] || fail "no pointer at ${ptr}"
  [[ "$(jq -r '.schema // ""' "$ptr")" == "https://infrashift.io/evidence-pointer/v1" ]] \
    || fail "${ptr} is not an evidence pointer"
  repo=$(jq -r '.repository // ""' "$ptr")
  dig=$(jq -r '.digest // ""' "$ptr")
  # The repository comes from the checked-out versions.json, never from the
  # pointer: a pointer may only name the private package of this very image.
  [[ "$repo" == "$want" ]] || fail "the pointer names ${repo}, but this leg's private package is ${want}"
  [[ "$dig" =~ ^sha256:[a-f0-9]{64}$ ]] || fail "the pointer carries a malformed digest '${dig}'"
  [[ "$(regctl manifest get --format '{{.Manifest.ArtifactType}}' "${repo}@${dig}" 2>/dev/null)" == "$ARTIFACT_TYPE" ]] \
    || fail "${repo}@${dig} is not an evidence artifact"
  tmp=$(mktemp -d)
  regctl artifact get "${repo}@${dig}" > "${tmp}/evidence.tar.gz" \
    || fail "cannot pull ${repo}@${dig}"
  # Plain files with plain names only: no directory, link, device or path.
  while IFS= read -r line; do
    [[ "${line:0:1}" == "-" ]] || fail "the evidence archive holds a non-regular entry: ${line}"
  done < <(tar -tvzf "${tmp}/evidence.tar.gz")
  while IFS= read -r name; do
    [[ "$name" =~ $NAME_RE ]] || fail "the evidence archive holds the entry '${name}', which is not a plain name"
  done < <(tar -tzf "${tmp}/evidence.tar.gz")
  mkdir -p "$dest"
  tar -C "$dest" --no-same-owner --no-same-permissions -xzf "${tmp}/evidence.tar.gz"
  rm -rf "$tmp"
  echo "private evidence: ${repo}@${dig} -> ${dest}/ ($(jq -r '.files | length' "$ptr") file(s) listed)"
}

redact() {
  jq -e '
    if (.cve_policy.per_platform | type) != "object" then error("not a review verdict") else . end
    | .redacted = {reason: "private source (ADR-013): the full verdict is the review attestation on the private image"}
    | .subject |= {leg, service, variant, kind, trustClass, enforcement, repository, tag, digest, private: true}
    | .checks = {}
    | .cve_policy.exceptions_applied = []
    | .cve_policy.per_platform |= with_entries(.value |= {
        allow, namespace, counts,
        violations: [ (.violations // [])[] | {code, message: "withheld: private source"} ],
        warnings: [], findings: [], observations: [] })
  ' "$1"
}

case "$CMD" in
  push)   push "${1:?evidence dir}" "${2:?repository}" "${3:?tag}" ;;
  pull)   pull "${1:?pointer}" "${2:?expected repository}" "${3:?dest dir}" ;;
  redact) redact "${1:?verdict}" ;;
  *) fail "unknown command '${CMD}'" ;;
esac

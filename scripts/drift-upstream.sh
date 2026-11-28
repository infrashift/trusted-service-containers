#!/usr/bin/env bash
# Detect upstream releases newer than our pins, within each entry's declared
# track, and rewrite versions.json in place.
#
# `track` is an ANCHORED regex bounding which upstream references a pin may
# legally move to. Widening one is a policy change, not a digest bump, which is
# why versions.json sits behind @infrashift/security-admins. Nothing here ever
# edits a track.
#
# Writes a markdown summary to $DRIFT_REPORT (default /tmp/drift-upstream.md).
set -euo pipefail

VERSIONS=versions.json
REPORT="${DRIFT_REPORT:-/tmp/drift-upstream.md}"
CHANGED=0
MIRROR_ROWS=""
BUILD_ROWS=""
PACKAGE_ROWS=""
TOOLCHAIN_ROWS=""
TC_MOVED=""
ALARMS=""
: > "$REPORT"

# Highest version-sorted tag matching an anchored track regex. The re-grep after
# sorting is what mechanically guarantees an out-of-track tag can never be
# proposed: sort -V is a heuristic, the track is the contract.
highest_matching() {
  local tags="$1" track="$2" cand
  cand=$(grep -E "$track" <<<"$tags" | sort -V | tail -1 || true)
  [[ -n "$cand" ]] || return 1
  grep -qE "$track" <<<"$cand" || return 1
  printf '%s' "$cand"
}

# ===========================================================================
# Mirror track
# ===========================================================================
while IFS=$'\t' read -r svc variant; do
  repo=$(jq -r --arg s "$svc" '.images[$s].upstreamRepo' "$VERSIONS")
  tag=$(jq -r    --arg s "$svc" --arg v "$variant" '.images[$s].variants[$v].tag'    "$VERSIONS")
  track=$(jq -r  --arg s "$svc" --arg v "$variant" '.images[$s].variants[$v].track'  "$VERSIONS")
  pinned=$(jq -r --arg s "$svc" --arg v "$variant" '.images[$s].variants[$v].digest' "$VERSIONS")
  if ! TAGS=$(regctl tag ls "$repo" 2>/dev/null); then
    echo "  ${svc}/${variant}: cannot list tags (auth required, or registry error)"
    ALARMS+="- \`${svc}/${variant}\`: tag listing failed. DHI needs an authenticated session; check the OIDC login."$'\n'
    continue
  fi

  MATCHES=$(grep -cE "$track" <<<"$TAGS" || true)
  CAND=$(highest_matching "$TAGS" "$track" || echo "")
  if [[ -z "$CAND" ]]; then
    ALARMS+="- \`${svc}/${variant}\`: no upstream tag matches its own track \`${track}\`. The pin or the track is wrong."$'\n'
    continue
  fi

  # Where the pinned tag currently points, regardless of any newer tag.
  LIVE=$(regctl manifest head --format '{{.GetDescriptor.Digest}}' "${repo}:${tag}" 2>/dev/null || echo "")

  if [[ "$MATCHES" -eq 1 && "$CAND" == "$tag" ]]; then
    # The track admits exactly one literal tag: a ROLLING tag. Upstream moves
    # the digest behind it on purpose -- that is how DHI ships its zero-CVE
    # rebuilds -- so a changed digest is expected and is the whole signal.
    if [[ -n "$LIVE" && "$LIVE" != "$pinned" ]]; then
      jq --arg s "$svc" --arg v "$variant" --arg d "$LIVE" \
        '.images[$s].variants[$v].digest = $d' "$VERSIONS" > "${VERSIONS}.tmp" && mv "${VERSIONS}.tmp" "$VERSIONS"
      MIRROR_ROWS+="| \`${svc}/${variant}\` | rolling | \`${tag}\` | \`${pinned:0:19}…\` | \`${LIVE:0:19}…\` | re-pinned |"$'\n'
      printf '  %-22s rolling tag moved: %s -> %s\n' "${svc}/${variant}" "${pinned:0:19}…" "${LIVE:0:19}…"
      CHANGED=1
    else
      printf '  %-22s current\n' "${svc}/${variant}"
    fi
    continue
  fi

  # The track admits several tags: they are IMMUTABLE version tags. A newer one
  # is a version bump; the pinned one changing underneath us is a retag, which
  # should never happen and is reported separately and loudly.
  if [[ -n "$LIVE" && "$LIVE" != "$pinned" ]]; then
    ALARMS+="- **UPSTREAM RETAG**: \`${repo}:${tag}\` was \`${pinned}\`, is now \`${LIVE}\`. An immutable version tag moved. Investigate before merging anything."$'\n'
  fi

  if [[ "$CAND" != "$tag" ]]; then
    NEWDIG=$(regctl manifest head --format '{{.GetDescriptor.Digest}}' "${repo}:${CAND}" 2>/dev/null || echo "")
    if [[ -z "$NEWDIG" ]]; then
      ALARMS+="- \`${svc}/${variant}\`: candidate \`${CAND}\` could not be resolved."$'\n'
      continue
    fi
    jq --arg s "$svc" --arg v "$variant" --arg t "$CAND" --arg d "$NEWDIG" \
      '.images[$s].variants[$v].tag = $t | .images[$s].variants[$v].digest = $d' \
      "$VERSIONS" > "${VERSIONS}.tmp" && mv "${VERSIONS}.tmp" "$VERSIONS"
    MIRROR_ROWS+="| \`${svc}/${variant}\` | tracked | \`${tag}\` → \`${CAND}\` | \`${pinned:0:19}…\` | \`${NEWDIG:0:19}…\` | bumped |"$'\n'
    printf '  %-22s new release within track: %s -> %s\n' "${svc}/${variant}" "$tag" "$CAND"
    CHANGED=1
  else
    printf '  %-22s current\n' "${svc}/${variant}"
  fi
done < <(jq -r '.images | to_entries[] | select(.value.kind=="mirror")
                | .key as $s | .value.variants | keys[] | [$s, .] | @tsv' "$VERSIONS")

# ===========================================================================
# Build track
# ===========================================================================
while read -r key; do
  # A private source (ADR-013) cannot be listed anonymously, and this job
  # holds no credential. Its bumps are reviewed manual edits; say so once
  # instead of raising a "could not list tags" alarm on every run.
  if [[ "$(jq -r --arg k "$key" '.sources[$k].private // false' "$VERSIONS")" == true ]]; then
    echo "skip: source ${key} is private (ADR-013); bump it by hand in a reviewed PR" >&2
    continue
  fi
  url=$(jq -r   --arg k "$key" '.sources[$k].url // ""'  "$VERSIONS")
  track=$(jq -r --arg k "$key" '.sources[$k].track'      "$VERSIONS")
  ref=$(jq -r   --arg k "$key" '.sources[$k].ref'        "$VERSIONS")
  # Sources with a `repos` map (Ory) have no single top-level url; probe any
  # member repo for the tag list, since they release in lockstep off one tag.
  if [[ -z "$url" ]]; then
    url=$(jq -r --arg k "$key" '[.sources[$k].repos[]?.url] | first // ""' "$VERSIONS")
  fi
  TAGS=$(git ls-remote --tags --refs "$url" 2>/dev/null | awk '{print $2}' | sed 's|refs/tags/||' || true)
  if [[ -z "$TAGS" ]]; then
    ALARMS+="- source \`${key}\`: could not list tags at ${url}."$'\n'
    continue
  fi
  CAND=$(highest_matching "$TAGS" "$track" || echo "")
  if [[ -z "$CAND" ]]; then
    ALARMS+="- source \`${key}\`: no upstream tag matches its own track \`${track}\`."$'\n'
    continue
  fi
  if [[ "$CAND" == "$ref" ]]; then
    printf '  %-22s current (%s)\n' "source/${key}" "$ref"
    continue
  fi

  printf '  %-22s new release within track: %s -> %s\n' "source/${key}" "$ref" "$CAND"
  jq --arg k "$key" --arg r "$CAND" '.sources[$k].ref = $r' "$VERSIONS" > "${VERSIONS}.tmp" && mv "${VERSIONS}.tmp" "$VERSIONS"

  # Resolve the commit for every repo under this source. Ory releases four
  # repos in lockstep off one tag; a partial bump is a bug, so they all move
  # together or the run fails.
  if jq -e --arg k "$key" '.sources[$k].repos' "$VERSIONS" >/dev/null 2>&1; then
    while read -r rname; do
      rurl=$(jq -r --arg k "$key" --arg r "$rname" '.sources[$k].repos[$r].url' "$VERSIONS")
      SHA=$(git ls-remote "$rurl" "refs/tags/${CAND}^{}" 2>/dev/null | awk '{print $1}' | head -1)
      [[ -z "$SHA" ]] && SHA=$(git ls-remote "$rurl" "refs/tags/${CAND}" 2>/dev/null | awk '{print $1}' | head -1)
      if [[ ! "$SHA" =~ ^[0-9a-f]{40}$ ]]; then
        ALARMS+="- source \`${key}/${rname}\`: tag \`${CAND}\` did not resolve to a commit. Lockstep bump aborted."$'\n'
        continue
      fi
      jq --arg k "$key" --arg r "$rname" --arg c "$SHA" \
        '.sources[$k].repos[$r].commit = $c' "$VERSIONS" > "${VERSIONS}.tmp" && mv "${VERSIONS}.tmp" "$VERSIONS"
      BUILD_ROWS+="| \`${key}/${rname}\` | \`${ref}\` → \`${CAND}\` | \`${SHA:0:12}\` |"$'\n'
    done < <(jq -r --arg k "$key" '.sources[$k].repos | keys[]' "$VERSIONS")
  else
    SHA=$(git ls-remote "$url" "refs/tags/${CAND}^{}" 2>/dev/null | awk '{print $1}' | head -1)
    [[ -z "$SHA" ]] && SHA=$(git ls-remote "$url" "refs/tags/${CAND}" 2>/dev/null | awk '{print $1}' | head -1)
    if [[ ! "$SHA" =~ ^[0-9a-f]{40}$ ]]; then
      ALARMS+="- source \`${key}\`: tag \`${CAND}\` did not resolve to a commit."$'\n'
      continue
    fi
    jq --arg k "$key" --arg c "$SHA" '.sources[$k].commit = $c' "$VERSIONS" > "${VERSIONS}.tmp" && mv "${VERSIONS}.tmp" "$VERSIONS"
    BUILD_ROWS+="| \`${key}\` | \`${ref}\` → \`${CAND}\` | \`${SHA:0:12}\` |"$'\n'

    # A pinned shortCommit is git's DYNAMIC abbreviation for the full repo, so
    # it cannot be sliced from the full SHA. Getting the length wrong changes
    # an embedded string and therefore the binary -- see
    # docs/build-track/dual-provenance.md.
    #
    # A FULL clone, never --filter=blob:none. git sizes an abbreviation from the
    # number of objects it can see, and a blobless clone sees no blobs: for
    # nats v2.14.7 it gave 8d8b69a8 where the release binaries embed
    # 8d8b69a8c (goreleaser runs in a full checkout). A full bare clone gives
    # 9, as it does for v2.14.5's d3bc04533. scripts/test-drift-upstream.sh
    # holds a repository where the two differ.
    if jq -e --arg k "$key" '.sources[$k].shortCommit' "$VERSIONS" >/dev/null 2>&1; then
      TMPC=$(mktemp -d)
      if git clone --quiet --bare "$url" "$TMPC/r" 2>/dev/null; then
        SHORT=$(git -C "$TMPC/r" rev-parse --short "$SHA" 2>/dev/null || echo "")
        if [[ -n "$SHORT" && "$SHA" == "$SHORT"* ]]; then
          jq --arg k "$key" --arg s "$SHORT" '.sources[$k].shortCommit = $s' "$VERSIONS" > "${VERSIONS}.tmp" && mv "${VERSIONS}.tmp" "$VERSIONS"
          BUILD_ROWS+="| \`${key}\` shortCommit | — | \`${SHORT}\` (${#SHORT} chars) |"$'\n'
        else
          ALARMS+="- source \`${key}\`: could not compute shortCommit; determine it manually before merging (see docs/build-track/dual-provenance.md)."$'\n'
        fi
      else
        ALARMS+="- source \`${key}\`: clone failed; shortCommit not updated."$'\n'
      fi
      rm -rf "$TMPC"
    fi
  fi

  # Re-point every crosscheck reference that embeds the old version string.
  # Vendors template their per-platform tags off the release version, with or
  # without a leading v, so both forms are substituted. A first-party entry
  # (ADR-008) has no crosscheck block -- there is no vendor image to move --
  # and is skipped; without the has() guard, `null | keys` aborts the run.
  OLD_BARE="${ref#v}"; NEW_BARE="${CAND#v}"
  while IFS=$'\t' read -r svc arch; do
    xrepo=$(jq -r --arg s "$svc" '.images[$s].crosscheck.image' "$VERSIONS")
    xtag=$(jq -r  --arg s "$svc" --arg a "$arch" '.images[$s].crosscheck[$a].tag' "$VERSIONS")
    NEWTAG="${xtag//$ref/$CAND}"; NEWTAG="${NEWTAG//$OLD_BARE/$NEW_BARE}"
    # The source moved and this reference did not follow: its tag does not
    # embed the old ref (dapr's source sat at v1.18.4-pre.* while its
    # crosscheck tags said 1.18.3). Silently skipping it leaves the new build
    # compared against the OLD release's binary.
    if [[ "$NEWTAG" == "$xtag" ]]; then
      ALARMS+="- \`${svc}\` crosscheck ${arch}: tag \`${xtag}\` does not embed the old source ref \`${ref}\`, so it was not moved to \`${CAND}\`. Re-pin it by hand (tag and per-platform digest) before merging."$'\n'
      continue
    fi
    # --platform, always. A multi-arch tag (nats: 2.14.x-alpine3.22) heads to
    # its INDEX digest, which the policy forbids here -- a crosscheck is pinned
    # per platform. On a single-platform tag (ory, dapr) --platform returns
    # the manifest itself, so this is correct for both shapes.
    XD=$(regctl manifest head --platform "linux/${arch}" --format '{{.GetDescriptor.Digest}}' "${xrepo}:${NEWTAG}" 2>/dev/null || echo "")
    if [[ -z "$XD" ]]; then
      ALARMS+="- \`${svc}\`: crosscheck tag \`${NEWTAG}\` could not be resolved; re-pin it manually."$'\n'
      continue
    fi
    jq --arg s "$svc" --arg a "$arch" --arg t "$NEWTAG" --arg d "$XD" \
      '.images[$s].crosscheck[$a].tag = $t | .images[$s].crosscheck[$a].digest = $d' \
      "$VERSIONS" > "${VERSIONS}.tmp" && mv "${VERSIONS}.tmp" "$VERSIONS"
    BUILD_ROWS+="| \`${svc}\` crosscheck ${arch} | \`${xtag}\` → \`${NEWTAG}\` | \`${XD:0:12}\` |"$'\n'
  done < <(jq -r --arg k "$key" '.images | to_entries[]
            | select(.value.kind=="build" and .value.source==$k and (.value | has("crosscheck")))
            | .key as $s | (.value.crosscheck | keys[] | select(. == "amd64" or . == "arm64")) as $a
            | [$s, $a] | @tsv' "$VERSIONS")

  # Hashes of the vendor's release tarballs are a second anchor this script
  # cannot recompute (they come from the vendor's Dockerfile). After a bump
  # they still describe the OLD release; say so rather than carry them over.
  while read -r svc; do
    ALARMS+="- \`${svc}\`: \`crosscheck.releaseTarballSha256\` still holds the \`${ref}\` tarball hashes. Take the \`${CAND}\` values from the vendor's release and re-confirm them before merging."$'\n'
  done < <(jq -r --arg k "$key" '.images | to_entries[]
            | select(.value.kind=="build" and .value.source==$k and (.value.crosscheck.releaseTarballSha256 // null) != null)
            | .key' "$VERSIONS")

  # Release assets (Prometheus's prebuilt web UI) are named after the release,
  # so the URL moves with the source. The hash cannot: this script has no
  # trusted place to read it from. It is left on the OLD release's value, which
  # scripts/fetch-assets.sh then rejects as a mismatch -- the proposal fails
  # closed until someone copies the new value from the vendor's checksums.
  while read -r aname; do
    aurl=$(jq -r --arg k "$key" --arg n "$aname" '.sources[$k].assets[$n].url' "$VERSIONS")
    NEWURL="${aurl//$ref/$CAND}"; NEWURL="${NEWURL//$OLD_BARE/$NEW_BARE}"
    if [[ "$NEWURL" == "$aurl" ]]; then
      ALARMS+="- source \`${key}\` asset \`${aname}\`: url does not embed \`${ref}\`, so it was not moved to \`${CAND}\`. Re-pin url and sha256 by hand before merging."$'\n'
      continue
    fi
    jq --arg k "$key" --arg n "$aname" --arg u "$NEWURL" '.sources[$k].assets[$n].url = $u' \
      "$VERSIONS" > "${VERSIONS}.tmp" && mv "${VERSIONS}.tmp" "$VERSIONS"
    BUILD_ROWS+="| \`${key}\` asset ${aname} | \`${ref}\` → \`${CAND}\` | url only |"$'\n'
    ALARMS+="- source \`${key}\` asset \`${aname}\`: url moved to \`${CAND}\`, but \`sha256\` still holds the \`${ref}\` hash. Copy the \`${CAND}\` value from the vendor's release checksums before merging; until then scripts/fetch-assets.sh fails the build on the mismatch."$'\n'
  done < <(jq -r --arg k "$key" '.sources[$k].assets // {} | keys[]' "$VERSIONS")

  # The release archive of a native source (ADR-010) is named after the
  # release too, so its URL moves the same way and its sha256 cannot: the
  # vendor publishes it elsewhere (Valkey: valkey-io/valkey-hashes). Left on
  # the OLD release's value, scripts/fetch-archive.sh fails the build on the
  # mismatch until someone copies the new value from that place.
  aurl=$(jq -r --arg k "$key" '.sources[$k].archive.url // ""' "$VERSIONS")
  if [[ -n "$aurl" ]]; then
    NEWURL="${aurl//$ref/$CAND}"; NEWURL="${NEWURL//$OLD_BARE/$NEW_BARE}"
    if [[ "$NEWURL" == "$aurl" ]]; then
      ALARMS+="- source \`${key}\` archive: url does not embed \`${ref}\`, so it was not moved to \`${CAND}\`. Re-pin url and sha256 by hand before merging."$'\n'
    else
      jq --arg k "$key" --arg u "$NEWURL" '.sources[$k].archive.url = $u' \
        "$VERSIONS" > "${VERSIONS}.tmp" && mv "${VERSIONS}.tmp" "$VERSIONS"
      BUILD_ROWS+="| \`${key}\` archive | \`${ref}\` → \`${CAND}\` | url only |"$'\n'
      ALARMS+="- source \`${key}\` archive: url moved to \`${CAND}\`, but \`sha256\` still holds the \`${ref}\` hash. Copy the \`${CAND}\` value from \`$(jq -r --arg k "$key" '.sources[$k].archive.hashSource // "the vendor"' "$VERSIONS")\` before merging; until then scripts/fetch-archive.sh fails the build on the mismatch."$'\n'
    fi
  fi

  CHANGED=1
done < <(jq -r '.sources | keys[]' "$VERSIONS")

# ===========================================================================
# Package track (ADR-009)
# ===========================================================================
# A package image pins exact NEVRAs from one signed repository. The proposal is
# the newest VERSION-RELEASE in that repository that (a) matches the entry's
# anchored track, (b) every pinned package name has, and (c) exists on EVERY
# architecture the image builds, with one version for all of them: the version
# is the release tag. Each architecture then takes its own newest release of
# that version, because PGDG can publish different releases per architecture.
#
# Nothing here verifies a signature. The proposal only names NEVRAs; the build
# installs them with gpgcheck=1 and repo_gpgcheck=1 against the committed key
# and fails on anything else. What this does check is the key itself: a key
# at keyUrl that differs from the committed copy is a rotation, and is
# reported for a reviewed PR rather than followed.

# repo_vrs <baseurl> <rpm-arch> <name>...: every VERSION-RELEASE that ALL the
# names have in the repository for that arch (or noarch), one per line.
repo_vrs() {
  local url="$1" rarch="$2"; shift 2
  local tmp href
  tmp=$(mktemp -d)
  if ! curl -fsSL --retry 3 "${url}/repodata/repomd.xml" -o "$tmp/repomd.xml"; then
    rm -rf "$tmp"; return 1
  fi
  href=$(grep -oE 'href="repodata/[^"]*primary\.xml[^"]*"' "$tmp/repomd.xml" | head -1 | sed -E 's/^href="//; s/"$//')
  if [[ -z "$href" ]] || ! curl -fsSL --retry 3 "${url}/${href}" -o "$tmp/primary"; then
    rm -rf "$tmp"; return 1
  fi
  case "$href" in
    *.gz)  gzip -dc "$tmp/primary" ;;
    *.xz)  xz -dc "$tmp/primary" ;;
    *.zst) zstd -dcq "$tmp/primary" ;;
    *)     cat "$tmp/primary" ;;
  esac > "$tmp/primary.xml" || { rm -rf "$tmp"; return 1; }
  python3 -I - "$tmp/primary.xml" "$rarch" "$@" <<'PYX'
import sys, xml.etree.ElementTree as ET
path, rarch, names = sys.argv[1], sys.argv[2], sys.argv[3:]
ns = {"c": "http://linux.duke.edu/metadata/common"}
have = {n: set() for n in names}
for pkg in ET.parse(path).getroot().findall("c:package", ns):
    n = pkg.find("c:name", ns).text
    a = pkg.find("c:arch", ns).text
    if n in have and a in (rarch, "noarch"):
        v = pkg.find("c:version", ns).attrib
        if v.get("epoch", "0") == "0":
            have[n].add(f'{v["ver"]}-{v["rel"]}')
common = set.intersection(*have.values()) if have else set()
print("\n".join(sorted(common)))
PYX
  local rc=$?
  rm -rf "$tmp"
  return $rc
}

while read -r svc; do
  repo=$(jq -r --arg s "$svc" '.images[$s].packages.repo' "$VERSIONS")
  track=$(jq -r --arg s "$svc" '.images[$s].packages.track' "$VERSIONS")
  ver=$(jq -r --arg s "$svc" '.images[$s].packages.version' "$VERSIONS")
  mapfile -t ARCHES < <(jq -r --arg s "$svc" '.images[$s].arches[]' "$VERSIONS")
  declare -A VRS=()
  ok=1
  for arch in "${ARCHES[@]}"; do
    url=$(jq -r --arg r "$repo" --arg a "$arch" '.packageRepos[$r][$a].baseurl // ""' "$VERSIONS")
    case "$arch" in amd64) rarch=x86_64 ;; arm64) rarch=aarch64 ;; *) rarch="$arch" ;; esac
    mapfile -t NAMES < <(jq -r --arg s "$svc" --arg a "$arch" '.images[$s].packages[$a][]?' "$VERSIONS" \
                          | sed -E 's/-[^-]+-[^-]+\.[^.]+$//')
    if [[ -z "$url" || ${#NAMES[@]} -eq 0 ]]; then
      ALARMS+="- package \`${svc}\` ${arch}: no repository URL or no pinned NEVRA to look up."$'\n'; ok=0; continue
    fi
    if ! list=$(repo_vrs "$url" "$rarch" "${NAMES[@]}"); then
      ALARMS+="- package \`${svc}\` ${arch}: could not read the repository metadata at ${url}."$'\n'; ok=0; continue
    fi
    # The re-grep after the sort is what guarantees an out-of-track
    # version-release can never be proposed, as for tags above.
    VRS[$arch]=$(grep -E "$track" <<<"$list" | sort -V || true)
    if [[ -z "${VRS[$arch]}" ]]; then
      ALARMS+="- package \`${svc}\` ${arch}: no version-release in ${url} matches its own track \`${track}\` for every pinned package."$'\n'; ok=0
    fi
  done
  if [[ "$ok" -ne 1 ]]; then unset VRS; continue; fi

  # The newest VERSION that every arch has inside the track.
  CANDV=""
  while read -r v; do
    [[ -n "$v" ]] || continue
    all=1
    for arch in "${ARCHES[@]}"; do
      grep -q "^${v//./\\.}-" <<<"${VRS[$arch]}" || { all=0; break; }
    done
    [[ "$all" -eq 1 ]] && CANDV="$v"
  done < <(for arch in "${ARCHES[@]}"; do sed -E 's/-[^-]+$//' <<<"${VRS[$arch]}"; done | sort -u -V)
  if [[ -z "$CANDV" ]]; then
    ALARMS+="- package \`${svc}\`: no version inside the track is published for every architecture (${ARCHES[*]})."$'\n'
    unset VRS; continue
  fi

  moved=0
  for arch in "${ARCHES[@]}"; do
    NEWVR=$(grep "^${CANDV//./\\.}-" <<<"${VRS[$arch]}" | sort -V | tail -1)
    grep -qE "$track" <<<"$NEWVR" || { ALARMS+="- package \`${svc}\` ${arch}: candidate \`${NEWVR}\` is outside the track; not proposed."$'\n'; continue; }
    OLD=$(jq -c --arg s "$svc" --arg a "$arch" '.images[$s].packages[$a]' "$VERSIONS")
    NEW=$(jq -c --arg vr "$NEWVR" 'map(capture("^(?<n>.+)-[^-]+-[^-]+\\.(?<a>[^.]+)$") | "\(.n)-\($vr).\(.a)")' <<<"$OLD")
    if [[ "$NEW" != "$OLD" ]]; then
      jq --arg s "$svc" --arg a "$arch" --argjson n "$NEW" '.images[$s].packages[$a] = $n' \
        "$VERSIONS" > "${VERSIONS}.tmp" && mv "${VERSIONS}.tmp" "$VERSIONS"
      OLDVR=$(jq -r '.[0] | capture("-(?<vr>[^-]+-[^-]+)\\.[^.]+$").vr' <<<"$OLD")
      PACKAGE_ROWS+="| \`${svc}\` | ${arch} | \`${OLDVR}\` → \`${NEWVR}\` | $(jq -r 'length' <<<"$NEW") NEVRA(s) |"$'\n'
      printf '  %-22s new release within track: %s -> %s\n' "package/${svc}/${arch}" "$OLDVR" "$NEWVR"
      moved=1
    fi
  done
  if [[ "$moved" -eq 1 ]]; then
    jq --arg s "$svc" --arg v "$CANDV" '.images[$s].packages.version = $v' \
      "$VERSIONS" > "${VERSIONS}.tmp" && mv "${VERSIONS}.tmp" "$VERSIONS"
    CHANGED=1
  else
    printf '  %-22s current (%s)\n' "package/${svc}" "$ver"
  fi
  unset VRS
done < <(jq -r '.images | to_entries[] | select(.value.kind == "package") | .key' "$VERSIONS")

# A key rotation is a reviewed change to the committed key, never a follow.
while IFS=$'\t' read -r repo arch kurl pinned; do
  [[ -n "$kurl" ]] || continue
  live=$(curl -fsSL --retry 3 "$kurl" 2>/dev/null | sha256sum | cut -d' ' -f1 || true)
  if [[ "$live" != "$pinned" ]]; then
    ALARMS+="- package repository \`${repo}\` ${arch}: the key at ${kurl} has sha256 \`${live:0:16}…\`, the committed copy \`${pinned:0:16}…\`. The vendor may have rotated its key. Review it and update the key, signerFileSha256 and signerFingerprint in a PR; nothing was changed."$'\n'
  fi
done < <(jq -r '.packageRepos // {} | to_entries[] | .key as $r | .value | to_entries[]
                | select(.key == "amd64" or .key == "arm64")
                | [$r, .key, (.value.keyUrl // ""), .value.signerFileSha256] | @tsv' "$VERSIONS")

# ===========================================================================
# Toolchains
# ===========================================================================
# The builder images every build-track leg compiles with. Their tag is a
# ROLLING minor tag (golang 1.26-trixie), and Go ships stdlib security fixes as
# patch releases behind it, so the digest moving is the whole signal -- exactly
# like a rolling mirror tag. Until 2026-10-13 nothing watched these: Go 1.26.9
# fixed a Critical and seven Highs on 2026-10-08, and the pin sat on 1.26.6
# until a new image's review tripped over them.
#
# goVersion is per toolchain and rewritten by the first arch that moves, so
# the "from" side of the report comes from a snapshot taken before any arch.
TC_WAS=$(jq -c '.toolchains // {} | map_values(.goVersion // "?")' "$VERSIONS")
while IFS=$'\t' read -r tc arch; do
  img=$(jq -r    --arg t "$tc" '.toolchains[$t].image' "$VERSIONS")
  tag=$(jq -r    --arg t "$tc" '.toolchains[$t].tag'   "$VERSIONS")
  pinned=$(jq -r --arg t "$tc" --arg a "$arch" '.toolchains[$t][$a].digest' "$VERSIONS")
  oldver=$(jq -r --arg t "$tc" '.[$t]' <<<"$TC_WAS")
  # --platform: the per-arch child, never the index. Same rule as the bases.
  LIVE=$(regctl manifest head --platform "linux/${arch}" --format '{{.GetDescriptor.Digest}}' "${img}:${tag}" 2>/dev/null || echo "")
  if [[ -z "$LIVE" ]]; then
    ALARMS+="- toolchain \`${tc}\` ${arch}: \`${img}:${tag}\` could not be resolved."$'\n'
    continue
  fi
  if [[ "$LIVE" == "$pinned" ]]; then
    printf '  %-22s current (go%s)\n' "toolchain/${tc}/${arch}" "$oldver"
    continue
  fi
  # The patch the new digest ships, from its own config. A digest bump with
  # goVersion left behind would put a wrong compiler version in front of the
  # reviewer, which is the thing goVersion exists to prevent.
  NEWVER=$(regctl image config "${img}@${LIVE}" 2>/dev/null \
             | jq -r '.config.Env[]? | select(startswith("GOLANG_VERSION=")) | ltrimstr("GOLANG_VERSION=")' || true)
  if [[ ! "$NEWVER" =~ ^1\.[0-9]+\.[0-9]+$ ]]; then
    ALARMS+="- toolchain \`${tc}\` ${arch}: \`${LIVE:0:19}…\` reports no readable GOLANG_VERSION; not re-pinned."$'\n'
    continue
  fi
  jq --arg t "$tc" --arg a "$arch" --arg d "$LIVE" --arg v "$NEWVER" \
    '.toolchains[$t][$a].digest = $d | .toolchains[$t].goVersion = $v' \
    "$VERSIONS" > "${VERSIONS}.tmp" && mv "${VERSIONS}.tmp" "$VERSIONS"
  TOOLCHAIN_ROWS+="| \`${tc}\` | ${arch} | go${oldver} → go${NEWVER} | \`${pinned:0:19}…\` | \`${LIVE:0:19}…\` |"$'\n'
  TC_MOVED+="${tc}"$'\n'
  printf '  %-22s rolling tag moved: go%s -> go%s\n' "toolchain/${tc}/${arch}" "$oldver" "$NEWVER"
  CHANGED=1
done < <(jq -r '.toolchains // {} | to_entries[] | .key as $t
                | .value | keys[] | select(. == "amd64" or . == "arm64") | [$t, .] | @tsv' "$VERSIONS")

# Every arch of a re-pinned toolchain must ship the version now recorded.
# Docker Official Images publish arches minutes apart, so a run that lands
# between them moves one arch and leaves the other -- and goVersion, which is
# per toolchain, would then describe only one of them. Read each pinned
# config back rather than trust the arch that happened to move.
while read -r tc; do
  [[ -n "$tc" ]] || continue
  img=$(jq -r --arg t "$tc" '.toolchains[$t].image' "$VERSIONS")
  rec=$(jq -r --arg t "$tc" '.toolchains[$t].goVersion' "$VERSIONS")
  while read -r arch; do
    d=$(jq -r --arg t "$tc" --arg a "$arch" '.toolchains[$t][$a].digest' "$VERSIONS")
    v=$(regctl image config "${img}@${d}" 2>/dev/null           | jq -r '.config.Env[]? | select(startswith("GOLANG_VERSION=")) | ltrimstr("GOLANG_VERSION=")' || true)
    if [[ "$v" != "$rec" ]]; then
      ALARMS+="- toolchain \`${tc}\` ${arch}: pinned digest ships go${v:-?}, but goVersion records go${rec}. The arches are out of step; re-run once the registry settles, before merging."$'\n'
    fi
  done < <(jq -r --arg t "$tc" '.toolchains[$t] | keys[] | select(. == "amd64" or . == "arm64")' "$VERSIONS")
done < <(printf '%s' "$TC_MOVED" | sort -u)

# ===========================================================================
# Report
# ===========================================================================
if [[ "$CHANGED" -eq 1 || -n "$ALARMS" ]]; then
  TODAY=$(date -u +'%Y-%m-%d')
  [[ "$CHANGED" -eq 1 ]] && {
    jq --arg d "$TODAY" '.images |= with_entries(.value.updated = $d)' "$VERSIONS" > "${VERSIONS}.tmp" && mv "${VERSIONS}.tmp" "$VERSIONS"; }
  {
    echo "Automated scan found upstream references newer than the pins in \`versions.json\`,"
    echo "within each entry's declared track. **No track was widened** — a track change is a"
    echo "policy decision and needs its own reviewed PR."
    echo
    [[ -n "$MIRROR_ROWS" ]] && { echo "### Mirror track"; echo; echo "| Image | Kind | Tag | Pinned | Current | |"; echo "|---|---|---|---|---|---|"; printf '%s' "$MIRROR_ROWS"; echo; }
    [[ -n "$BUILD_ROWS" ]]  && { echo "### Build track"; echo; echo "| Entry | Ref | New value |"; echo "|---|---|---|"; printf '%s' "$BUILD_ROWS"; echo; }
    [[ -n "$PACKAGE_ROWS" ]] && { echo "### Package track"; echo; echo "| Image | Arch | Version-release | Pins |"; echo "|---|---|---|---|"; printf '%s' "$PACKAGE_ROWS"; echo
      echo "A package bump changes the PostgreSQL (or other) minor release inside the image. Read the vendor's release notes."; echo; }
    [[ -n "$TOOLCHAIN_ROWS" ]] && { echo "### Toolchains"; echo; echo "| Toolchain | Arch | Compiler | Pinned | Current |"; echo "|---|---|---|---|---|"; printf '%s' "$TOOLCHAIN_ROWS"; echo
      echo "A toolchain bump rebuilds **every build-track image that compiles with it**. Go patch releases are"
      echo "usually security releases; check https://go.dev/doc/devel/release for what this one fixes."; echo; }
    [[ -n "$ALARMS" ]] && { echo "### Needs attention"; echo; printf '%s' "$ALARMS"; echo; }
    echo "### Before merging"
    echo
    echo '```'
    echo "make -f Ops.mk verify-pins   # re-resolve every pin"
    echo "make -f Ops.mk validate      # schema, policy, lints"
    echo '```'
    echo
    echo "A build-track bump also moves the source commit, so read the upstream release"
    echo "notes: these are application version changes, not just rebuilds."
  } > "$REPORT"
  if [[ "$CHANGED" -eq 1 ]]; then echo "drift detected; versions.json updated"; else echo "no drift, but items need attention"; fi
else
  echo "No upstream drift: every pin is the newest reference within its track." > "$REPORT"
  echo "no drift"
fi

# CHANGED gates whether a branch is pushed; alarms alone must not produce an
# empty proposal PR. They still reach the tracking issue and the step summary.
[[ -n "$ALARMS" ]] && echo "alarms=1" >> "${GITHUB_OUTPUT:-/dev/null}" || echo "alarms=0" >> "${GITHUB_OUTPUT:-/dev/null}"

echo "changed=${CHANGED}" >> "${GITHUB_OUTPUT:-/dev/null}"

#!/usr/bin/env bash
# Exercise the private source path (ADR-013) against fixtures and stubs:
#   private-source.sh   classify / is-private / namespace / visibility / packages
#   fetch-private.sh    refuses a public source and a missing credential
#   build-leg.sh        refuses a private leg that holds the credential, and one
#                       whose private fetch did not run
#   review-leg.sh       refuses public evidence for a private leg, and a pointer
#                       for a public one
#   private-evidence.sh push/pull round trip, a foreign repository, an unsafe
#                       archive, and a redaction that leaves no CVE behind
# Nothing here contacts a network or a registry: GHCR is a stub `gh`, the
# registry is an ocidir:// layout.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="${HERE}/.."
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

fail() { echo "error: test-private-source: $*" >&2; exit 1; }
# expect_fail <name> <grep-pattern> <cmd...>: the command must fail AND say why.
expect_fail() {
  local name="$1" pat="$2"; shift 2
  if "$@" > "$TMP/cmd.out" 2>&1; then fail "${name}: succeeded, expected a refusal"; fi
  grep -qE "$pat" "$TMP/cmd.out" || { cat "$TMP/cmd.out" >&2; fail "${name}: refused, but not with /${pat}/"; }
}
expect_ok() {
  local name="$1"; shift
  "$@" > "$TMP/cmd.out" 2>&1 || { cat "$TMP/cmd.out" >&2; fail "${name}: failed"; }
}

D="sha256:$(printf 'a%.0s' {1..64})"
C="$(printf '1%.0s' {1..40})"
REASON="An infrashift service with no vendor image, so no vendor binary exists to compare."

# --- A work tree: the real scripts, a fixture versions.json -----------------
W="$TMP/w"
mkdir -p "$W/scripts" "$W/.github/pdp/public-keys"
cp "$ROOT"/scripts/*.sh "$W/scripts/"
cat > "$W/versions.json" <<EOF
{
  "schemaVersion": 2,
  "sources": {
    "pub":      {"track": "^v1\\\\.[0-9]+\\\\.[0-9]+\$", "ref": "v1.0.0", "url": "https://github.com/ory/x", "commit": "$C"},
    "priv":     {"track": "^v0\\\\.1\\\\.[0-9]+\$", "ref": "v0.1.0", "url": "https://github.com/infrashift/acp", "commit": "$C", "private": true},
    "privmods": {"track": "^v0\\\\.1\\\\.[0-9]+\$", "ref": "v0.1.0", "url": "https://github.com/infrashift/forge", "commit": "$C", "private": true,
                 "privateGoModules": ["github.com/infrashift/acp"]},
    "strflag":  {"track": "^v0\\\\.1\\\\.[0-9]+\$", "ref": "v0.1.0", "url": "https://github.com/infrashift/s", "commit": "$C", "private": "true"},
    "vendor":   {"track": "^v0\\\\.1\\\\.[0-9]+\$", "ref": "v0.1.0", "url": "https://github.com/ory/keto", "commit": "$C", "private": true},
    "modspub":  {"track": "^v0\\\\.1\\\\.[0-9]+\$", "ref": "v0.1.0", "url": "https://github.com/infrashift/m", "commit": "$C",
                 "privateGoModules": ["github.com/infrashift/acp"]},
    "badmod":   {"track": "^v0\\\\.1\\\\.[0-9]+\$", "ref": "v0.1.0", "url": "https://github.com/infrashift/b", "commit": "$C", "private": true,
                 "privateGoModules": ["github.com/ory/x"]},
    "keyed":    {"track": "^v0\\\\.1\\\\.[0-9]+\$", "ref": "v0.1.0", "private": true, "repos": {"r": {"url": "https://github.com/infrashift/r", "commit": "$C"}}}
  },
  "toolchains": {"go": {"image": "docker.io/library/golang", "amd64": {"digest": "$D"}}},
  "bases": {"micro": {"image": "ghcr.io/infrashift/trusted-base-images/trusted/ubi9-micro", "verifyKey": "k.pub", "amd64": {"digest": "$D"}},
            "minimal": {"image": "ghcr.io/infrashift/trusted-base-images/trusted/ubi9-minimal", "verifyKey": "k.pub", "amd64": {"digest": "$D"}}},
  "images": {
    "mir":      {"kind": "mirror", "upstreamTrust": "none", "variants": {}},
    "pubimg":   {"kind": "build", "source": "pub", "upstreamTrust": "internal", "toolchain": "go", "base": "micro", "caSource": "minimal",
                 "enforcement": "observe", "arches": ["amd64"], "containerfile": "Containerfiles/pubimg.Containerfile",
                 "build": {"installPath": "/usr/bin/x"}, "crosscheck": {"image": "docker.io/oryd/x", "binaryPath": "/x", "reproducibilityTier": "best-effort", "amd64": {"digest": "$D"}}},
    "privimg":  {"kind": "build", "source": "priv", "upstreamTrust": "internal", "toolchain": "go", "base": "micro", "caSource": "minimal",
                 "enforcement": "observe", "arches": ["amd64"], "containerfile": "Containerfiles/privimg.Containerfile",
                 "build": {"installPath": "/usr/bin/acp"}, "firstParty": {"noVendorBinary": true, "reason": "$REASON"}},
    "modsimg":  {"kind": "build", "source": "privmods", "upstreamTrust": "internal", "toolchain": "go", "base": "micro", "caSource": "minimal",
                 "enforcement": "observe", "arches": ["amd64"], "build": {"installPath": "/usr/bin/f"}, "firstParty": {"noVendorBinary": true, "reason": "$REASON"}},
    "strimg":   {"kind": "build", "source": "strflag"},
    "vendimg":  {"kind": "build", "source": "vendor"},
    "modspubimg": {"kind": "build", "source": "modspub"},
    "badmodimg":  {"kind": "build", "source": "badmod"},
    "keyedimg": {"kind": "build", "source": "keyed", "repo": "r"},
    "natimg":   {"kind": "native", "source": "priv"}
  }
}
EOF
cd "$W"
PS=./scripts/private-source.sh

# --- classify / is-private / namespace ---------------------------------------
[[ "$($PS is-private pubimg)" == false ]]  || fail "a public source classified private"
[[ "$($PS is-private mir)" == false ]]     || fail "a mirror classified private"
[[ "$($PS is-private privimg)" == true ]]  || fail "a private source classified public"
[[ "$($PS classify modsimg | jq -c '.modules')" == '["github.com/infrashift/acp"]' ]] || fail "privateGoModules not classified"
for ns in development quarantine trusted; do
  [[ "$($PS namespace pubimg "$ns")" == "$ns" ]]          || fail "public ${ns} namespace"
  [[ "$($PS namespace privimg "$ns")" == "${ns}-private" ]] || fail "private ${ns} namespace"
done
expect_fail "namespace outside the set" "not development, quarantine or trusted" $PS namespace privimg release
expect_fail "string flag"            "not a boolean"                          $PS is-private strimg
expect_fail "vendor url"             "not a repository under https://github.com/infrashift/" $PS is-private vendimg
expect_fail "modules, public source" "not private: true"                      $PS is-private modspubimg
expect_fail "foreign module"         "is not a module under github.com/infrashift/" $PS is-private badmodimg
expect_fail "repo-keyed private"     "not repos"                              $PS is-private keyedimg
expect_fail "native kind"            "only kind build has the private fetch"  $PS is-private natimg
expect_fail "unknown image"          "no image entry"                         $PS is-private nope

# --- visibility, against a stub gh -------------------------------------------
mkdir -p "$TMP/bin"
cat > "$TMP/bin/gh" <<'EOF'
#!/usr/bin/env bash
# $2 is the API path. STUB_VIS is the visibility to report; "error" exits 1.
printf '%s\n' "$2" >> "$GH_LOG"
case "${STUB_VIS}" in
  error) echo "gh: Not Found (HTTP 404)" >&2; exit 1 ;;
  *) echo "$STUB_VIS" ;;
esac
EOF
chmod +x "$TMP/bin/gh"
export GH_LOG="$TMP/gh.log"
REPO=ghcr.io/infrashift/trusted-service-containers/development-private/privimg
STUB_VIS=private PATH="$TMP/bin:$PATH" expect_ok "visibility private" $PS visibility "$REPO"
grep -qx 'orgs/infrashift/packages/container/trusted-service-containers%2Fdevelopment-private%2Fprivimg' "$GH_LOG" \
  || fail "visibility asked the wrong API path: $(tail -1 "$GH_LOG")"
for v in public internal "" PRIVATE; do
  STUB_VIS="$v" PATH="$TMP/bin:$PATH" expect_fail "visibility '${v}'" "not 'private'" $PS visibility "$REPO"
done
STUB_VIS=error PATH="$TMP/bin:$PATH" expect_fail "visibility API error" "cannot read the visibility" $PS visibility "$REPO"
STUB_VIS=private PATH="$TMP/bin:$PATH" expect_fail "public namespace" "not under a -private namespace" \
  $PS visibility ghcr.io/infrashift/trusted-service-containers/development/privimg
STUB_VIS=private PATH="$TMP/bin:$PATH" expect_fail "foreign registry" "not a GHCR repository" \
  $PS visibility docker.io/infrashift/trusted-service-containers/development-private/privimg

# packages: drop the fixture images that fail to classify on purpose.
jq 'del(.images.strimg, .images.vendimg, .images.modspubimg, .images.badmodimg, .images.keyedimg, .images.natimg)' versions.json > "$TMP/v2.json"
[[ "$($PS packages "$TMP/v2.json" | wc -l)" -eq 6 ]] || fail "packages: expected 3 namespaces x 2 private images"
STUB_VIS=private PATH="$TMP/bin:$PATH" expect_ok "packages --check, all private" $PS packages --check "$TMP/v2.json"
STUB_VIS=public PATH="$TMP/bin:$PATH" expect_fail "packages --check, public" "NOT-READY" $PS packages --check "$TMP/v2.json"

# --- fetch-private.sh refuses before it contacts anything --------------------
expect_fail "fetch, public source" "not declared private" ./scripts/fetch-private.sh pubimg
PRIVATE_SOURCE_READ_TOKEN="" expect_fail "fetch, no credential" "PRIVATE_SOURCE_READ_TOKEN is empty" ./scripts/fetch-private.sh privimg
[[ ! -e src/privimg ]] || fail "fetch-private.sh created src/privimg without a credential"

# --- build-leg.sh: the credential never reaches the build step ---------------
LEGENV=(SERVICE=privimg LEG=privimg-runtime ARCH=amd64 PR_NUM=1 GITHUB_REPOSITORY=infrashift/trusted-service-containers)
expect_fail "build with the credential" "holds a git credential" \
  env "${LEGENV[@]}" PRIVATE_SOURCE_READ_TOKEN=x ./scripts/build-leg.sh
expect_fail "build with a git config override" "holds a git credential" \
  env "${LEGENV[@]}" GIT_CONFIG_COUNT=1 ./scripts/build-leg.sh
expect_fail "build without the private fetch" "private fetch step did not run" \
  env "${LEGENV[@]}" ./scripts/build-leg.sh
[[ -d evidence-private && ! -e evidence/private-evidence.json ]] || fail "a private build did not keep its evidence out of evidence/"
mkdir -p src/.meta
echo "{\"commit\": \"$(printf '2%.0s' {1..40})\", \"modules\": []}" > src/.meta/privimg.private-fetch
expect_fail "build, marker of another commit" "versions.json pins" env "${LEGENV[@]}" ./scripts/build-leg.sh
rm -rf src evidence evidence-private

# --- review-leg.sh: private evidence only through the private package --------
RVENV=(SERVICE=privimg LEG=privimg-runtime VARIANT=runtime KIND=build ARCH=amd64 HEAD_SHA="$C" GITHUB_REPOSITORY=infrashift/trusted-service-containers)
mkdir -p evidence && echo '{}' > evidence/subject.json && echo '{}' > evidence/private-evidence.json
expect_fail "review, public evidence of a private leg" "only private-evidence.json may be there" \
  env "${RVENV[@]}" ./scripts/review-leg.sh
rm -rf evidence; mkdir -p evidence && echo '{}' > evidence/private-evidence.json
expect_fail "review, pointer for a public leg" "does not declare its source private" \
  env "${RVENV[@]/SERVICE=privimg/SERVICE=pubimg}" ./scripts/review-leg.sh
STUB_VIS=public PATH="$TMP/bin:$PATH" expect_fail "review, package not private" "not 'private'" \
  env "${RVENV[@]}" ./scripts/review-leg.sh
rm -rf evidence

# --- private-evidence.sh ------------------------------------------------------
PE=./scripts/private-evidence.sh
mkdir -p "$TMP/ev"
echo '{"subject": 1}' > "$TMP/ev/subject.json"; echo sig > "$TMP/ev/subject.json.sig"
expect_ok "evidence push" sh -c "$PE push '$TMP/ev' 'ocidir://$TMP/reg' pr-1-v0.1.0-amd64-evidence > '$TMP/ptr.json'"
[[ "$(jq -r '.files | join(",")' "$TMP/ptr.json")" == "subject.json,subject.json.sig" ]] || fail "evidence pointer lists the wrong files"
expect_ok "evidence pull" $PE pull "$TMP/ptr.json" "ocidir://$TMP/reg" "$TMP/out"
cmp -s "$TMP/ev/subject.json" "$TMP/out/subject.json" || fail "evidence round trip changed subject.json"
expect_fail "evidence pull, foreign repository" "this leg's private package is" \
  $PE pull "$TMP/ptr.json" "ocidir://$TMP/other" "$TMP/out2"
jq '.digest = "sha256:zz"' "$TMP/ptr.json" > "$TMP/ptr-bad.json"
expect_fail "evidence pull, malformed digest" "malformed digest" $PE pull "$TMP/ptr-bad.json" "ocidir://$TMP/reg" "$TMP/out3"
# An archive with a path entry, pushed with the right artifact type.
mkdir -p "$TMP/evil/sub" && echo x > "$TMP/evil/sub/x.json"
tar -C "$TMP/evil" -czf "$TMP/evil.tar.gz" sub/x.json
regctl artifact put --artifact-type application/vnd.infrashift.evidence.v1 \
  --file "$TMP/evil.tar.gz" --file-media-type application/vnd.infrashift.evidence.v1.tar+gzip \
  "ocidir://$TMP/reg:evil" >/dev/null
jq --arg d "$(regctl manifest head --format '{{.GetDescriptor.Digest}}' "ocidir://$TMP/reg:evil")" '.digest = $d' "$TMP/ptr.json" > "$TMP/ptr-evil.json"
expect_fail "evidence pull, unsafe archive" "non-regular entry|not a plain name" \
  $PE pull "$TMP/ptr-evil.json" "ocidir://$TMP/reg" "$TMP/out4"
[[ ! -e "$TMP/out4/sub" ]] || fail "an unsafe archive was unpacked"

# The redaction keeps outcome and counts, and no identifier of a finding.
jq -n '{
  metadata: {buildRunId: "7"}, verdict: "PASS", namespace: "quarantine",
  subject: {leg: "privimg-runtime", service: "privimg", variant: "runtime", kind: "build", trustClass: "internal",
            enforcement: "observe", repository: "r", tag: "t", digest: "d", platforms: [{child_digest: "x"}], provenanceMode: "first-party"},
  checks: {upstream_verification: {result: "Verified", detail: "secret detail"}},
  cve_policy: {result: "PASS", exceptions_applied: [{id: "CVE-2026-0001", package: "golang.org/x/net"}],
    per_platform: {"linux-amd64": {allow: true, namespace: "quarantine", counts: {blocking: 1, waived: 1, recorded: 2},
      violations: [{code: "CVE_BLOCKING", message: "CVE-2026-0002 in golang.org/x/net", remediation_hint: "bump x/net"}],
      warnings: [{code: "W", message: "CVE-2026-0003"}], findings: [{id: "CVE-2026-0004"}],
      observations: [{code: "FIRST_PARTY_BUILD", from_source_sha256: "abc"}]}}}}' > "$TMP/verdict.json"
$PE redact "$TMP/verdict.json" > "$TMP/redacted.json" || fail "redact failed"
if grep -qE 'CVE-|golang\.org|secret detail|abc|bump' "$TMP/redacted.json"; then
  fail "the redacted verdict still names a finding: $(cat "$TMP/redacted.json")"
fi
jq -e '.metadata.buildRunId == "7" and .verdict == "PASS" and .namespace == "quarantine"
       and .subject.private == true and .subject.leg == "privimg-runtime"
       and .cve_policy.per_platform["linux-amd64"].counts.blocking == 1
       and .cve_policy.per_platform["linux-amd64"].violations[0].code == "CVE_BLOCKING"' "$TMP/redacted.json" >/dev/null \
  || fail "the redacted verdict lost the outcome, the counts or the build run id"
echo '{"not": "a verdict"}' > "$TMP/nv.json"
expect_fail "redact a non-verdict" "not a review verdict" $PE redact "$TMP/nv.json"

echo "OK: the private source path refuses a malformed declaration, a public or unreadable package, a missing or leaked credential and public evidence; its evidence round-trips by digest and its public verdict names no finding"

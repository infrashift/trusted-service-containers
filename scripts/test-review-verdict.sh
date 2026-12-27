#!/usr/bin/env bash
# Run the two jq blocks of review-leg.sh that carry the findings (the OPA input
# and the signed verdict) on a large input and on a small one. The blocks are
# extracted from the script, not copied, so this tests the code that runs.
#
# Why this exists: both blocks passed the findings as one argument. Linux limits
# one argument to 128 KiB, so on 2026-12-27 the review of the postgres mirror
# stopped with "Argument list too long" and gave no verdict.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LEG_SCRIPT="${HERE}/review-leg.sh"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

fail() { echo "error: test-review-verdict: $*" >&2; exit 1; }

# --- Extract the blocks; /tmp becomes the temporary directory of the test ---
python3 - "$LEG_SCRIPT" "$TMP" <<'EOF'
import re, sys
src, tmp = open(sys.argv[1]).read(), sys.argv[2]
blocks = {
    'input': r"(?ms)^  FINDINGS=\$\(jq.*?> \"/tmp/opa-input-\$\{slug\}\.json\"$",
    'verdict': r"(?ms)^printf '%s' \"\$PER_PLATFORM\".*?> review-verdict\.json$",
}
for name, pattern in blocks.items():
    found = re.findall(pattern, src)
    if len(found) != 1:
        sys.exit(f"expected one '{name}' block in review-leg.sh, found {len(found)}")
    open(f"{tmp}/{name}.sh", 'w').write(found[0].replace('/tmp/', tmp + '/') + '\n')
EOF

# Each variable that the blocks read. The values do not matter to the size.
export KIND=mirror EVALUATED_AT=2026-01-01T00:00:00Z SERVICE=svc VARIANT=runtime ENFORCEMENT=enforce
export DEST_REPO=repo LIVE_DIGEST=sha256:0 CONFIG_USER=1001 LABELS='{}' IMG_KEYRING='' REPO_TRUST=dhi
export SIG_STATE=verified VERIFIED_WITH=key KEYRING_PINNED='' KEYRING_FETCHED='' ATT_SBOM=present
export ATT_PROV=present ATT_VEX=absent MIRROR_BLOCK=null BUILD_BLOCK=null PACKAGE_BLOCK=null
export NATIVE_BLOCK=null PUB_KEYS='[]' LEG=svc-runtime DEST_TAG=tag LEG_VERDICT=FAIL
export LEG_NAMESPACE=quarantine DECLARED_MODE='' HEAD_SHA=0 PR_NUM=1 BUILD_RUN_ID=2 REVIEW_RUN_ID=3
export PLATFORMS='[]' CHECKS='{}' EV="$TMP" slug=linux-amd64 cve_file=cve.json

run_case() { # <name> <number of findings> <large|small>
  local n="$2" got
  jq -n --argjson n "$n" '{matches: [range($n) | {
      vulnerability: {id: "CVE-2026-\(.)", severity: "High", fix: {state: "fixed"}},
      artifact: {name: "package-\(.)", version: "1.0"}}]}' > "$TMP/cve.json"
  (cd "$TMP" && bash -euo pipefail -c '. ./input.sh') || fail "$1: the OPA input block failed"
  got=$(jq '.scan_results.findings | length' "$TMP/opa-input-linux-amd64.json")
  [[ "$got" == "$n" ]] || fail "$1: the OPA input has ${got} finding(s), expected ${n}"
  [[ "$(jq '.scan_results.high_count' "$TMP/opa-input-linux-amd64.json")" == "$n" ]] \
    || fail "$1: high_count is wrong"

  jq -c '{"linux-amd64": {allow: false, findings: .scan_results.findings}}' \
    "$TMP/opa-input-linux-amd64.json" > "$TMP/pp"
  jq -c '.scan_results.findings' "$TMP/opa-input-linux-amd64.json" > "$TMP/wv"
  if [[ "$3" == large ]]; then
    [[ "$(stat -c %s "$TMP/pp")" -gt 131072 ]] || fail "$1: the input is under the limit, so it proves nothing"
  fi
  # Shell variables, as in review-leg.sh. An exported one would hit the limit.
  # shellcheck disable=SC2034 # verdict.sh, sourced here, reads both
  (cd "$TMP" && PER_PLATFORM=$(<pp) && ALL_WAIVED=$(<wv) && . ./verdict.sh) \
    || fail "$1: the verdict block failed"
  jq -e --argjson n "$n" '
      .verdict == "FAIL" and .namespace == "quarantine" and .cve_policy.result == "FAIL"
      and (.cve_policy.per_platform["linux-amd64"].findings | length) == $n
      and .cve_policy.per_platform["linux-amd64"].allow == false
      and (.cve_policy.exceptions_applied | length) == $n' "$TMP/review-verdict.json" >/dev/null \
    || fail "$1: the verdict lost or changed data"
  echo "ok: $1"
}

run_case "no finding" 0 small
run_case "three findings" 3 small
run_case "2000 findings, over the limit of one argument" 2000 large
echo "test-review-verdict: all cases passed"

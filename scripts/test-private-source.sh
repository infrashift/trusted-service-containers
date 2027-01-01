#!/usr/bin/env bash
# Exercise the private source path (ADR-013) against fixtures and stubs:
#   private-source.sh   classify / is-private
#   fetch-private.sh    refuses a public source and a missing credential
#   build-leg.sh        refuses a private leg that holds the credential, and one
#                       whose private fetch did not run; a private leg builds
#                       into the public development/ namespace
#   lint-workflows.sh   check 13: the credential is in the fetch step only
#   the tree            no script, workflow or policy routes an image to a
#                       -private namespace any more
# Nothing here contacts a network or a registry.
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
cp -r "$ROOT"/.github/workflows "$W/.github/"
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
    "dirs":     {"track": "^v0\\\\.1\\\\.[0-9]+\$", "ref": "v0.1.0", "url": "https://github.com/infrashift/forge", "commit": "$C", "private": true,
                 "privateGoModules": ["github.com/infrashift/acp"], "goModuleDirs": ["tools/acp"]},
    "updir":    {"track": "^v0\\\\.1\\\\.[0-9]+\$", "ref": "v0.1.0", "url": "https://github.com/infrashift/forge", "commit": "$C", "private": true,
                 "privateGoModules": ["github.com/infrashift/acp"], "goModuleDirs": ["tools/../../acp"]},
    "dirsonly": {"track": "^v0\\\\.1\\\\.[0-9]+\$", "ref": "v0.1.0", "url": "https://github.com/infrashift/forge", "commit": "$C", "private": true,
                 "goModuleDirs": ["tools/acp"]},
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
    "dirsimg":  {"kind": "build", "source": "dirs"},
    "updirimg": {"kind": "build", "source": "updir"},
    "dirsonlyimg": {"kind": "build", "source": "dirsonly"},
    "keyedimg": {"kind": "build", "source": "keyed", "repo": "r"},
    "natimg":   {"kind": "native", "source": "priv"}
  }
}
EOF
cd "$W"
PS=./scripts/private-source.sh

# --- classify / is-private ---------------------------------------------------
[[ "$($PS is-private pubimg)" == false ]]  || fail "a public source classified private"
[[ "$($PS is-private mir)" == false ]]     || fail "a mirror classified private"
[[ "$($PS is-private privimg)" == true ]]  || fail "a private source classified public"
[[ "$($PS classify modsimg | jq -c '.modules')" == '["github.com/infrashift/acp"]' ]] || fail "privateGoModules not classified"
[[ "$($PS classify dirsimg | jq -c '.dirs')" == '["tools/acp"]' ]] || fail "goModuleDirs not classified"
expect_fail "a directory out of the source" "is not a directory of the source" $PS is-private updirimg
expect_fail "directories, no modules" "no privateGoModules" $PS is-private dirsonlyimg
expect_fail "string flag"            "not a boolean"                          $PS is-private strimg
expect_fail "vendor url"             "not a repository under https://github.com/infrashift/" $PS is-private vendimg
expect_fail "modules, public source" "not private: true"                      $PS is-private modspubimg
expect_fail "foreign module"         "is not a module under github.com/infrashift/" $PS is-private badmodimg
expect_fail "repo-keyed private"     "not repos"                              $PS is-private keyedimg
expect_fail "native kind"            "only kind build has the private fetch"  $PS is-private natimg
expect_fail "unknown image"          "no image entry"                         $PS is-private nope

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
# A private source changes the fetch only: the leg builds into the public
# development/ namespace, with the evidence in the public evidence/ directory.
grep -q 'builds into ghcr.io/infrashift/trusted-service-containers/development/privimg$' "$TMP/cmd.out" \
  || { cat "$TMP/cmd.out" >&2; fail "a private leg does not build into the public development/ namespace"; }
[[ -d evidence && ! -e evidence-private ]] || fail "a private build did not use the public evidence/ directory"
mkdir -p src/.meta
echo "{\"commit\": \"$(printf '2%.0s' {1..40})\", \"modules\": []}" > src/.meta/privimg.private-fetch
expect_fail "build, marker of another commit" "versions.json pins" env "${LEGENV[@]}" ./scripts/build-leg.sh
rm -rf src evidence evidence-private

# --- lint-workflows.sh check 13: the credential stays in the fetch step -----
expect_ok "lint-workflows, the real workflows" ./scripts/lint-workflows.sh
grep -q 'private source credential in one step only *OK' "$TMP/cmd.out" || fail "lint-workflows did not run check 13"
cp -r .github/workflows "$TMP/wf.orig"
mutate() {  # mutate <python expression over s>: edit build.yml in place
  python3 -c 'import sys; p=".github/workflows/build.yml"; s=open(p).read(); n=eval(sys.argv[1]); assert n != s, "no change"; open(p,"w").write(n)' "$1"
}
restore() { rm -rf .github/workflows; cp -r "$TMP/wf.orig" .github/workflows; }
# The credential added to the build step, which runs the source's smoke tests.
mutate 's.replace("          COSIGN_PASSWORD: ${{ secrets.COSIGN_PASSWORD }}\n        run: ./scripts/build-leg.sh", "          COSIGN_PASSWORD: ${{ secrets.COSIGN_PASSWORD }}\n          PRIVATE_SOURCE_READ_TOKEN: ${{ secrets.PRIVATE_SOURCE_READ_TOKEN }}\n        run: ./scripts/build-leg.sh")'
expect_fail "lint-workflows, credential in the build step" "expected exactly one step" ./scripts/lint-workflows.sh
restore
# The fetch step without its guard runs for a public source too.
mutate 's.replace("        if: steps.source.outputs.private == \x27true\x27\n", "")'
expect_fail "lint-workflows, unguarded fetch step" "must run only when" ./scripts/lint-workflows.sh
restore
# The fetch step runs more than the fetch script.
mutate 's.replace("run: ./scripts/fetch-private.sh \"$SERVICE\"", "run: ./scripts/fetch-private.sh \"$SERVICE\" && ./scripts/build-leg.sh")'
expect_fail "lint-workflows, fetch step runs more" "must run only ./scripts/fetch-private.sh" ./scripts/lint-workflows.sh
restore

# --- no -private namespace is left anywhere --------------------------------
# The first design routed a private-source image to development-private/,
# quarantine-private/ and trusted-private/. The owner chose public images
# (ADR-013, amended 2026-11-28): no script, workflow or policy names them.
if HITS=$(grep -rnE '(development|quarantine|trusted)-private' "$ROOT/scripts" "$ROOT/.github" "$ROOT/Ops.mk" \
            | grep -v '^'"$ROOT"'/scripts/test-private-source\.sh:' \
            | grep -v '^'"$ROOT"'/\.github/pdp/policies_test\.rego:'); then
  echo "$HITS" >&2
  fail "a script, workflow or policy still names a -private namespace"
fi
[[ ! -e "$ROOT/scripts/private-evidence.sh" ]] || fail "scripts/private-evidence.sh is back"

echo "OK: the private source path refuses a malformed declaration and a missing or leaked credential, keeps the credential in the fetch step only, and publishes to the public namespaces"

#!/usr/bin/env bash
# Fetch the source of a PRIVATE build entry (ADR-013), and the private Go
# modules it requires, with the read-only credential. This is the ONLY step
# that holds the credential: build.yml passes PRIVATE_SOURCE_READ_TOKEN to
# this step and to no other, and build-leg.sh refuses to run while it is set.
#
# Usage: fetch-private.sh <service>
# Env:   PRIVATE_SOURCE_READ_TOKEN  read-only token: Contents read on the
#                                   private infrashift repositories
#        ARCH                       amd64|arm64 (the toolchain platform)
#
# What it does, and nothing more:
#   1. Refuses unless versions.json declares the source private, with a URL
#      under https://github.com/infrashift/ (scripts/private-source.sh).
#   2. Fetches the pinned commit with scripts/fetch-source.sh. git gets the
#      credential as an HTTP header scoped to https://github.com/ through the
#      environment, so it is never on a command line, in .git/config or in
#      the build context.
#   3. For each sources.<s>.privateGoModules entry, runs `go mod download` in
#      the pinned toolchain image, with the checkout mounted read-only and the
#      credential in a git config file mounted read-only. `go mod download`
#      fetches and verifies module content against go.sum; it runs no code of
#      the module. The module cache goes to src/.gomodcache/<service>/, which
#      the Containerfile copies into the builder and uses with GOPROXY=off.
#
# A fork pull request gets no secrets, so the token is empty there and this
# script fails closed before it contacts anything.
set -euo pipefail

SERVICE="${1:?service}"
fail() { echo "::error::fetch-private: ${SERVICE}: $*" >&2; exit 1; }

CLS=$(./scripts/private-source.sh classify "$SERVICE") || fail "the private declaration does not validate"
[[ "$(jq -r '.private' <<<"$CLS")" == true ]] \
  || fail "the source is not declared private; a public source is fetched anonymously by build-leg.sh, never with the credential"

TOKEN="${PRIVATE_SOURCE_READ_TOKEN:-}"
[[ -n "$TOKEN" ]] || fail "PRIVATE_SOURCE_READ_TOKEN is empty. It is a secret of the Build-Actor environment; a pull request from a fork never gets it, and the owner must create it first (runbook: Set up the private source path). Nothing was fetched."

SRC_KEY=$(jq -r '.source' <<<"$CLS")
URL=$(jq -r '.url' <<<"$CLS")
COMMIT=$(jq -r '.commit' <<<"$CLS")
REF=$(jq -r --arg s "$SRC_KEY" '.sources[$s].ref' versions.json)

# GitHub masks the secret itself in the log, not a value derived from it.
HEADER="AUTHORIZATION: basic $(printf 'x-access-token:%s' "$TOKEN" | base64 -w0)"
echo "::add-mask::$(printf 'x-access-token:%s' "$TOKEN" | base64 -w0)"
unset TOKEN PRIVATE_SOURCE_READ_TOKEN

# --- 1. The source, at the pinned commit -----------------------------------
# Scoped to https://github.com/: git sends the header to no other host. The
# URL was already held to https://github.com/infrashift/<repo>.
GIT_CONFIG_COUNT=1 \
GIT_CONFIG_KEY_0='http.https://github.com/.extraheader' \
GIT_CONFIG_VALUE_0="$HEADER" \
GIT_TERMINAL_PROMPT=0 \
  ./scripts/fetch-source.sh "$SERVICE" "$URL" "$COMMIT" "$REF"

# Nothing of the credential may persist in the checkout: its .git directory
# goes into the build context.
if git -C "src/${SERVICE}" config --list --show-origin 2>/dev/null | grep -qi 'extraheader\|authorization'; then
  fail "the checkout's git config holds a credential; refusing to continue"
fi
if grep -rqiF 'x-access-token' "src/${SERVICE}/.git" 2>/dev/null; then
  fail "the checkout's .git directory holds the credential; refusing to continue"
fi

# --- 2. The private Go modules, downloaded outside the build ----------------
MODULES=$(jq -r '.modules | join(",")' <<<"$CLS")
CACHE="src/.gomodcache/${SERVICE}"
# -modcacherw below keeps the cache writable, so a re-run can remove it.
rm -rf "$CACHE"
if [[ -n "$MODULES" ]]; then
  : "${ARCH:?ARCH is required to download the private Go modules}"
  TC_KEY=$(jq -r --arg s "$SERVICE" '.images[$s].toolchain' versions.json)
  TC_IMG=$(jq -r --arg k "$TC_KEY" '.toolchains[$k].image' versions.json)
  TC_DIGEST=$(jq -r --arg k "$TC_KEY" --arg a "$ARCH" '.toolchains[$k][$a].digest' versions.json)
  [[ "$TC_DIGEST" =~ ^sha256:[a-f0-9]{64}$ ]] || fail "toolchains.${TC_KEY}.${ARCH}.digest is not pinned"

  SECRETS=$(mktemp -d)
  trap 'rm -rf "$SECRETS"' EXIT
  chmod 700 "$SECRETS"
  printf '[http "https://github.com/"]\n\textraheader = %s\n' "$HEADER" > "${SECRETS}/gitconfig"
  chmod 600 "${SECRETS}/gitconfig"
  mkdir -p "$CACHE"

  # GOPRIVATE: these modules bypass the public proxy and checksum database and
  # come straight from GitHub with the header; every other module comes from
  # the public proxy as in any build. go.sum verifies all of them.
  CTR=$(buildah from --pull=missing --platform "linux/${ARCH}" "${TC_IMG}@${TC_DIGEST}")
  # shellcheck disable=SC2064
  trap "buildah rm '${CTR}' >/dev/null 2>&1 || true; rm -rf '${SECRETS}'" EXIT
  # The root module, then each directory with a go.mod of its own.
  for dir in . $(jq -r '.dirs[]' <<<"$CLS"); do
    [[ -f "src/${SERVICE}/${dir}/go.mod" ]] || fail "sources.${SRC_KEY}.goModuleDirs names ${dir}, which has no go.mod"
    buildah run \
      --volume "${PWD}/src/${SERVICE}:/src:ro" \
      --volume "${PWD}/${CACHE}:/gomodcache:rw" \
      --volume "${SECRETS}/gitconfig:/run/fetch/gitconfig:ro" \
      --env GIT_CONFIG_GLOBAL=/run/fetch/gitconfig \
      --env GIT_TERMINAL_PROMPT=0 \
      --env GOMODCACHE=/gomodcache \
      --env GOPRIVATE="$MODULES" \
      --env GOFLAGS="-mod=readonly -modcacherw" \
      --env GOTOOLCHAIN=local \
      --env GOWORK=off \
      --workingdir "/src/${dir}" \
      "$CTR" -- go mod download \
      || fail "go mod download failed in ${dir} for the private module(s) ${MODULES}"
  done

  for m in $(jq -r '.modules[]' <<<"$CLS"); do
    ls -d "${CACHE}/cache/download/${m}/@v" >/dev/null 2>&1 \
      || fail "the module cache holds no download of ${m}; is it really required by go.mod?"
  done
  if grep -rqiF 'x-access-token' "$CACHE" 2>/dev/null; then
    fail "the module cache holds the credential; refusing to continue"
  fi
  echo "private Go module(s) ${MODULES}: downloaded into ${CACHE}/"
fi

# The marker build-leg.sh requires before it builds a private source: the
# commit this step fetched, and that the module cache is (or is not) needed.
mkdir -p src/.meta
jq -n --arg c "$COMMIT" --arg m "$MODULES" '{commit: $c, modules: ($m | split(",") | map(select(length > 0)))}' \
  > "src/.meta/${SERVICE}.private-fetch"
echo "OK: private source ${SERVICE} fetched at ${COMMIT}"

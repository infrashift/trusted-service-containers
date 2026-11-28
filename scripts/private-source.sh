#!/usr/bin/env bash
# The private source path (ADR-013): which images build from a private
# repository, where their images may go, and whether that place is private.
#
# Usage:
#   private-source.sh classify   <service> [versions.json]
#       One JSON object: {"service","private","source","url","commit","modules"}.
#       Fails on a malformed or contradictory declaration.
#   private-source.sh is-private <service> [versions.json]
#       Prints `true` or `false`.
#   private-source.sh namespace  <service> <development|quarantine|trusted> [versions.json]
#       Prints the GHCR namespace for the image: the given one for a public
#       source, <namespace>-private for a private source.
#   private-source.sh visibility <ghcr.io/org/repo/namespace/service>
#       Exits 0 only when GHCR reports the package visibility `private`.
#       Needs GH_TOKEN. A package that does not exist, an API error, `public`
#       and `internal` all fail: nothing is pushed into a package that is not
#       already private.
#   private-source.sh packages [--check] [versions.json]
#       Lists every GHCR package that a private image needs, one per line.
#       With --check, also asks GHCR for the visibility of each (needs GH_TOKEN)
#       and fails unless each one exists and is private.
#
# The declaration is `sources.<name>.private: true` in versions.json, with
# `sources.<name>.privateGoModules` for private Go modules that the build
# downloads. The review actor re-derives the same facts from the checked-out
# versions.json; the repo gate (VERSIONS_PRIVATE_*) and the leg gate
# (PRIVATE_*) decide. Keep PRIVATE_URL_RE and PRIVATE_MODULE_RE in step with
# first_party_source_pattern and private_module_pattern in
# .github/pdp/policies.rego; scripts/test-private-source.sh holds both.
set -euo pipefail

CMD="${1:?usage: private-source.sh classify|is-private|namespace|visibility|packages ...}"
shift

PRIVATE_URL_RE='^https://github\.com/infrashift/[A-Za-z0-9][A-Za-z0-9._-]*$'
PRIVATE_MODULE_RE='^github\.com/infrashift/[A-Za-z0-9][A-Za-z0-9._-]*$'
# GHCR repositories this repository may push to. A private image goes only
# under the -private namespaces.
GHCR_REPO_RE='^ghcr\.io/([a-z0-9][a-z0-9-]*)/([a-z0-9][a-z0-9._-]*)/((development|quarantine|trusted)(-private)?)/([a-z0-9][a-z0-9._-]*)$'

fail() { echo "::error::private-source: $*" >&2; exit 1; }

classify() {
  local svc="$1" versions="$2" img kind src private url repo_key commit modules
  img=$(jq -ce --arg s "$svc" '.images[$s] | select(type == "object")' "$versions") \
    || fail "${svc}: no image entry in ${versions}"
  kind=$(jq -r '.kind // ""' <<<"$img")
  src=$(jq -r '.source // ""' <<<"$img")

  # A mirror has no source; a native python image pins a lock, not a source.
  if [[ -z "$src" ]]; then
    jq -cn --arg s "$svc" '{service: $s, private: false, source: "", url: "", commit: "", modules: []}'
    return 0
  fi
  jq -e --arg k "$src" '.sources[$k] | type == "object"' "$versions" >/dev/null \
    || fail "${svc}: source '${src}' is not in sources"

  # Absent is false. Anything other than a JSON boolean is refused: a string
  # "true" or "false" would read one way here and another way somewhere else.
  private=$(jq -r --arg k "$src" '.sources[$k] | if has("private") then (.private | if type == "boolean" then tostring else "malformed" end) else "false" end' "$versions")
  [[ "$private" == true || "$private" == false ]] \
    || fail "${svc}: sources.${src}.private is not a boolean"

  modules=$(jq -c --arg k "$src" '.sources[$k].privateGoModules // []' "$versions")
  jq -e 'type == "array"' <<<"$modules" >/dev/null || fail "${svc}: sources.${src}.privateGoModules is not an array"
  while read -r m; do
    [[ "$m" =~ $PRIVATE_MODULE_RE ]] \
      || fail "${svc}: sources.${src}.privateGoModules entry '${m}' is not a module under github.com/infrashift/"
  done < <(jq -r '.[] | if type == "string" then . else "<not-a-string>" end' <<<"$modules")
  if [[ "$private" == false && "$(jq 'length' <<<"$modules")" -gt 0 ]]; then
    fail "${svc}: sources.${src} declares privateGoModules but not private: true; an image that embeds a private module is private"
  fi

  if [[ "$private" == true ]]; then
    [[ "$kind" == build ]] \
      || fail "${svc}: kind '${kind}' may not use the private source '${src}'; only kind build has the private fetch"
    repo_key=$(jq -r '.repo // ""' <<<"$img")
    [[ -z "$repo_key" ]] \
      || fail "${svc}: a private source must pin one repository in sources.${src}.url, not repos"
    url=$(jq -r --arg k "$src" '.sources[$k].url // ""' "$versions")
    [[ "$url" =~ $PRIVATE_URL_RE ]] \
      || fail "${svc}: sources.${src} is private but its url '${url:-<none>}' is not a repository under https://github.com/infrashift/; the credential goes nowhere else"
    commit=$(jq -r --arg k "$src" '.sources[$k].commit // ""' "$versions")
    [[ "$commit" =~ ^[0-9a-f]{40}$ ]] || fail "${svc}: sources.${src}.commit is not a 40-hex commit"
  else
    url=$(jq -r --arg k "$src" '.sources[$k].url // ""' "$versions")
    commit=$(jq -r --arg k "$src" '.sources[$k].commit // ""' "$versions")
  fi

  jq -cn --arg s "$svc" --argjson p "$private" --arg src "$src" --arg u "$url" \
         --arg c "$commit" --argjson m "$modules" \
    '{service: $s, private: $p, source: $src, url: $u, commit: $c, modules: $m}'
}

visibility() {
  local ref="$1" org repo ns pkg enc out vis
  [[ "$ref" =~ $GHCR_REPO_RE ]] || fail "'${ref}' is not a GHCR repository of this pipeline"
  org="${BASH_REMATCH[1]}"; repo="${BASH_REMATCH[2]}"; ns="${BASH_REMATCH[3]}"
  [[ "$ns" == *-private ]] || fail "${ref} is not under a -private namespace"
  pkg="${repo}/${ns}/${BASH_REMATCH[6]}"
  enc="${pkg//\//%2F}"
  # The API error goes to the log; it carries no credential. A 404 means the
  # package does not exist yet: GHCR would create it on the first push, with a
  # visibility this pipeline does not control, so that also fails.
  if ! out=$(gh api "orgs/${org}/packages/container/${enc}" --jq '.visibility' 2>&1); then
    fail "cannot read the visibility of the package ${pkg} in ${org} (${out//$'\n'/ }). The owner must create it as a private package and grant this repository write access first (runbook: Set up the private source path). Nothing was pushed."
  fi
  vis="$out"
  [[ "$vis" == private ]] \
    || fail "the package ${pkg} in ${org} has the visibility '${vis}', not 'private'. A private-source image goes only into a private package. Nothing more is pushed."
  echo "package ${pkg}: private"
}

packages() {
  local check="$1" versions="$2" org repo svc ns failed=0 errf
  errf=$(mktemp)
  org=$(jq -r '.destinationRegistry // "ghcr.io/infrashift/trusted-service-containers"' "$versions" | cut -d/ -f2)
  repo=$(jq -r '.destinationRegistry // "ghcr.io/infrashift/trusted-service-containers"' "$versions" | cut -d/ -f3)
  while read -r svc; do
    [[ "$(classify "$svc" "$versions" | jq -r '.private')" == true ]] || continue
    for ns in development-private quarantine-private trusted-private; do
      if [[ "$check" == true ]]; then
        # A subshell: visibility() exits on a refusal, and the list goes on.
        if ( visibility "ghcr.io/${org}/${repo}/${ns}/${svc}" ) >/dev/null 2>"$errf"; then
          echo "ghcr.io/${org}/${repo}/${ns}/${svc} private"
        else
          echo "ghcr.io/${org}/${repo}/${ns}/${svc} NOT-READY: $(sed 's/^::error::private-source: //' "$errf")"
          failed=1
        fi
      else
        echo "ghcr.io/${org}/${repo}/${ns}/${svc}"
      fi
    done
  done < <(jq -r '.images | keys[]' "$versions")
  rm -f "$errf"
  return "$failed"
}

case "$CMD" in
  classify)
    classify "${1:?service}" "${2:-versions.json}" ;;
  is-private)
    classify "${1:?service}" "${2:-versions.json}" | jq -r '.private' ;;
  namespace)
    SVC="${1:?service}"; NS="${2:?namespace}"
    case "$NS" in development|quarantine|trusted) ;; *) fail "namespace '${NS}' is not development, quarantine or trusted" ;; esac
    if [[ "$(classify "$SVC" "${3:-versions.json}" | jq -r '.private')" == true ]]; then
      echo "${NS}-private"
    else
      echo "$NS"
    fi ;;
  visibility)
    visibility "${1:?ghcr repository}" ;;
  packages)
    CHECK=false
    if [[ "${1:-}" == --check ]]; then CHECK=true; shift; fi
    packages "$CHECK" "${1:-versions.json}" ;;
  *) fail "unknown command '${CMD}'" ;;
esac

#!/usr/bin/env bash
# The private source path (ADR-013): which images build from a private
# repository. A private source changes only how CI fetches it: with the
# read-only credential, in one step (scripts/fetch-private.sh). Its image is
# published, signed and attested like every other image, to the public
# namespaces.
#
# Usage:
#   private-source.sh classify   <service> [versions.json]
#       One JSON object: {"service","private","source","url","commit","modules","dirs"}.
#       Fails on a malformed or contradictory declaration.
#   private-source.sh is-private <service> [versions.json]
#       Prints `true` or `false`.
#
# The declaration is `sources.<name>.private: true` in versions.json, with
# `sources.<name>.privateGoModules` for private Go modules that the fetch
# downloads. The repo gate (VERSIONS_PRIVATE_*) holds the same rules. Keep
# PRIVATE_URL_RE and PRIVATE_MODULE_RE in step with first_party_source_pattern
# and private_module_pattern in .github/pdp/policies.rego;
# scripts/test-private-source.sh holds both.
set -euo pipefail

CMD="${1:?usage: private-source.sh classify|is-private ...}"
shift

PRIVATE_URL_RE='^https://github\.com/infrashift/[A-Za-z0-9][A-Za-z0-9._-]*$'
MODULE_DIR_RE='^[a-z0-9][a-z0-9-]*(/[a-z0-9][a-z0-9-]*)*$'
PRIVATE_MODULE_RE='^github\.com/infrashift/[A-Za-z0-9][A-Za-z0-9._-]*$'

fail() { echo "::error::private-source: $*" >&2; exit 1; }

classify() {
  local svc="$1" versions="$2" img kind src private url repo_key commit modules dirs d
  img=$(jq -ce --arg s "$svc" '.images[$s] | select(type == "object")' "$versions") \
    || fail "${svc}: no image entry in ${versions}"
  kind=$(jq -r '.kind // ""' <<<"$img")
  src=$(jq -r '.source // ""' <<<"$img")

  # A mirror has no source; a native python image pins a lock, not a source.
  if [[ -z "$src" ]]; then
    jq -cn --arg s "$svc" '{service: $s, private: false, source: "", url: "", commit: "", modules: [], dirs: []}'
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
    fail "${svc}: sources.${src} declares privateGoModules but not private: true; only a private source is fetched with the credential that reads the module"
  fi

  # Directories with a go.mod of their own. A path out of the checkout is
  # refused: the fetch runs there while it holds the credential.
  dirs=$(jq -c --arg k "$src" '.sources[$k].goModuleDirs // []' "$versions")
  jq -e 'type == "array"' <<<"$dirs" >/dev/null || fail "${svc}: sources.${src}.goModuleDirs is not an array"
  while read -r d; do
    [[ "$d" =~ $MODULE_DIR_RE ]] || fail "${svc}: sources.${src}.goModuleDirs entry '${d}' is not a directory of the source"
  done < <(jq -r '.[] | if type == "string" then . else "<not-a-string>" end' <<<"$dirs")
  if [[ "$(jq 'length' <<<"$dirs")" -gt 0 && "$(jq 'length' <<<"$modules")" -eq 0 ]]; then
    fail "${svc}: sources.${src} declares goModuleDirs but no privateGoModules; only the private fetch reads them"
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
         --arg c "$commit" --argjson m "$modules" --argjson d "$dirs" \
    '{service: $s, private: $p, source: $src, url: $u, commit: $c, modules: $m, dirs: $d}'
}

case "$CMD" in
  classify)
    classify "${1:?service}" "${2:-versions.json}" ;;
  is-private)
    classify "${1:?service}" "${2:-versions.json}" | jq -r '.private' ;;
  *) fail "unknown command '${CMD}'" ;;
esac

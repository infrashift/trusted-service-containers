#!/usr/bin/env bash
# Mechanical drift checks across the workflow set.
#
# Every check here corresponds to a drift the reference repo actually suffered:
# a paths filter that fell out of sync with the gate's regex (it has a dedicated
# fix commit for that), a required status context spelled differently in two
# places, and actions pinned by tag rather than SHA.
set -euo pipefail

fail=0
err() { echo "error: $*" >&2; fail=1; }
ok()  { printf '  %-52s %s\n' "$1" "OK"; }

WF=.github/workflows

# --- 1. Every uses: is pinned to a 40-hex commit SHA -----------------------
if grep -rhoE '^\s*(- )?uses: \S+' "$WF" | grep -qvE '@[0-9a-f]{40}$'; then
  err "unpinned action(s):"
  grep -rhoE '^\s*(- )?uses: \S+' "$WF" | grep -vE '@[0-9a-f]{40}$' >&2
else
  ok "all actions SHA-pinned"
fi

# --- 2. workflow_run references resolve to a real workflow name -----------
python3 - <<'PY' || exit 1
import glob, sys, yaml
names = {}
for f in glob.glob('.github/workflows/*.yml'):
    names[yaml.safe_load(open(f))['name']] = f
bad = False
for f in glob.glob('.github/workflows/*.yml'):
    d = yaml.safe_load(open(f))
    on = d.get(True) or d.get('on')   # YAML 1.1 parses bare `on:` as boolean True
    if not isinstance(on, dict):
        continue
    for w in (on.get('workflow_run') or {}).get('workflows', []):
        if w not in names:
            print(f"error: {f} triggers on workflow_run of {w!r}, which no workflow declares", file=sys.stderr)
            bad = True
print("  %-52s %s" % ("workflow_run references resolve", "OK"))
sys.exit(1 if bad else 0)
PY
[ $? -eq 0 ] || fail=1

# --- 3. The injection guard is byte-identical in all three consumers -------
# build-matrix.json crosses a trust boundary three times. If one copy of the
# guard drifts, that boundary is unguarded and nothing else would notice.
guard_hash() {
  awk '/if ! jq -e .$/,/build-matrix.json > \/dev\/null; then/' "$1" \
    | grep -vE '^\s*$' | sed 's/^[[:space:]]*//' | sha256sum | cut -d' ' -f1
}
H_BUILD=$(guard_hash "$WF/build.yml")
H_REVIEW=$(guard_hash "$WF/review.yml")
H_RELEASE=$(guard_hash "$WF/release.yml")
if [[ -z "$H_BUILD" || "$H_BUILD" != "$H_REVIEW" || "$H_BUILD" != "$H_RELEASE" ]]; then
  err "matrix injection guard differs between build.yml / review.yml / release.yml"
  err "  build=${H_BUILD:0:16} review=${H_REVIEW:0:16} release=${H_RELEASE:0:16}"
else
  ok "matrix injection guard identical (3 copies)"
fi

# --- 4. The commit-status context is one string, spelled once --------------
CONTEXTS=$(grep -rhoE '\-f context="[^"]+"' "$WF" | sed 's/.*context="//; s/"//' | sort -u)
if [[ "$(wc -l <<<"$CONTEXTS")" -ne 1 ]]; then
  err "more than one commit-status context in use:"; echo "$CONTEXTS" >&2
elif [[ "$CONTEXTS" != "review/cve-policy" ]]; then
  err "unexpected commit-status context: $CONTEXTS"
else
  ok "commit status context: review/cve-policy"
fi
# Both the seeder and the resolver must exist, or a required check hangs forever.
grep -q 'context="review/cve-policy"' "$WF/pr-gate.yml" || err "pr-gate.yml does not seed review/cve-policy"
grep -q 'context="review/cve-policy"' "$WF/review.yml"  || err "review.yml does not resolve review/cve-policy"

# --- 5. pr-gate's BUILD_PATHS regex covers build.yml's paths filter --------
python3 - <<'PY' || fail=1
import re, sys, yaml
b = yaml.safe_load(open('.github/workflows/build.yml'))
on = b.get(True) or b.get('on')
paths = (on.get('pull_request') or {}).get('paths', [])
src = open('.github/workflows/pr-gate.yml').read()
m = re.search(r"BUILD_PATHS='([^']+)'", src)
if not m:
    print("error: pr-gate.yml has no BUILD_PATHS regex", file=sys.stderr); sys.exit(1)
rx = re.compile(m.group(1))
missing = []
for p in paths:
    # Turn a glob into a representative path the regex must match.
    probe = p.replace('/**', '/x').replace('**/', '').replace('*', 'x')
    if not rx.search(probe):
        missing.append((p, probe))
if missing:
    for p, probe in missing:
        print(f"error: build.yml watches {p!r} but pr-gate BUILD_PATHS does not match {probe!r}", file=sys.stderr)
    sys.exit(1)
print("  %-52s %s" % (f"pr-gate BUILD_PATHS covers build.yml paths ({len(paths)})", "OK"))
PY

# --- 6. Least privilege: top-level permissions must be empty --------------
python3 - <<'PY' || fail=1
import glob, sys, yaml
bad = False
for f in sorted(glob.glob('.github/workflows/*.yml')):
    d = yaml.safe_load(open(f))
    if d.get('permissions') != {}:
        print(f"error: {f} does not declare `permissions: {{}}` at top level", file=sys.stderr)
        bad = True
print("  %-52s %s" % ("top-level permissions: {} everywhere", "OK"))
sys.exit(1 if bad else 0)
PY

# --- 7. Signing jobs bind an environment ----------------------------------
# The environment key is the ENTIRE key-isolation mechanism: all three actors
# read the same secret name, and which key they get is decided solely by this.
python3 - <<'PY' || fail=1
import glob, sys, yaml
bad = False
for f in sorted(glob.glob('.github/workflows/*.yml')):
    d = yaml.safe_load(open(f))
    for name, job in (d.get('jobs') or {}).items():
        uses_key = 'COSIGN_PRIVATE_KEY' in yaml.dump(job)
        if uses_key and not job.get('environment'):
            print(f"error: {f}:{name} uses COSIGN_PRIVATE_KEY without an environment: binding", file=sys.stderr)
            bad = True
print("  %-52s %s" % ("every signing job binds an environment", "OK"))
sys.exit(1 if bad else 0)
PY

# --- 8. Referenced scripts exist and are executable ------------------------
while read -r s; do
  [[ -x "${s#./}" ]] || err "workflow references ${s}, which is missing or not executable"
done < <(grep -rhoE '\./scripts/[a-z-]+\.(sh|py)' "$WF" | sort -u)
ok "referenced scripts present"

# --- 9. --replace is never passed to cosign attest ------------------------
# It was safe in the reference; here it would DELETE the vendor attestations the
# mirror exists to preserve, and clobber the amd64 SBOM when writing arm64.
# Exclude this file (it names the flag in order to forbid it) and comment lines.
HITS=$(grep -rn 'cosign attest' scripts/ "$WF" \
        | grep -v '^scripts/lint-workflows\.sh:' \
        | grep -vE ':[[:space:]]*#' \
        | grep -- '--replace' || true)
if [[ -n "$HITS" ]]; then
  err "cosign attest --replace found; it would destroy mirrored vendor attestations:"
  echo "$HITS" >&2
else
  ok "no cosign attest --replace"
fi

# --- 10. cosign comes from install-tools.sh, and only from there ----------
# sigstore/cosign-installer restated COSIGN_VERSION as its `cosign-release:`
# input in FIVE steps, kept in step with tools.lock by a comment on one of them
# and by nothing mechanical -- the same shape as the paths/BUILD_PATHS drift
# above. It also fetched a bootstrap binary through its own curl, outside
# install-tools.sh's retry, which cost a 24-leg build one leg twice in a row.
# Both problems are structural, so forbid the action rather than re-sync it.
# This file names it in order to forbid it, so exclude this file.
HITS=$(grep -rn 'cosign-installer\|cosign-release:' scripts/ "$WF" \
        | grep -v '^scripts/lint-workflows\.sh:' \
        | grep -vE ':[[:space:]]*#' || true)
if [[ -n "$HITS" ]]; then
  err "cosign must be installed via scripts/install-tools.sh (which pins its sha256), not by the installer action:"
  echo "$HITS" >&2
else
  ok "cosign installed only via install-tools.sh"
fi

# Every job that signs must actually install cosign. Catching this here beats
# discovering it as `cosign: command not found` inside the signing step.
python3 - <<'PY2' || fail=1
import glob, sys, yaml
bad = False
for f in sorted(glob.glob('.github/workflows/*.yml')):
    d = yaml.safe_load(open(f)) or {}
    for name, job in (d.get('jobs') or {}).items():
        dumped = yaml.dump(job)
        if 'COSIGN_PRIVATE_KEY' not in dumped:
            continue
        installs = [t for s in (job.get('steps') or [])
                      for t in [s.get('run') or '']
                      if 'install-tools.sh' in t and ' cosign' in t]
        if not installs:
            print(f"error: {f}:{name} signs with COSIGN_PRIVATE_KEY but no step installs cosign via install-tools.sh", file=sys.stderr)
            bad = True
if not bad:
    print("  %-52s %s" % ("every signing job installs cosign", "OK"))
sys.exit(1 if bad else 0)
PY2

# --- 11. The build matrix follows references, not just image entries ------
# build.yml selects legs by diffing .images. A toolchain bump that also touched
# one image entry used to rebuild only that image: every other Go image kept
# the old compiler, and the PR stayed green because the legs that would have
# failed review never ran. Run build.yml's own expression, extracted from the
# workflow, against a fixture -- a behavioural check, not a grep for its text.
python3 - <<'PY3' || fail=1
import json, re, subprocess, sys, yaml
w = yaml.safe_load(open('.github/workflows/build.yml'))
prog = None
for job in w['jobs'].values():
    for st in job.get('steps') or []:
        m = re.search(r"CHANGED=\$\(jq -c --argjson base \"\$BASE\" '(.*?)' versions\.json\)", st.get('run') or '', re.S)
        if m:
            prog = m.group(1)
if prog is None:
    print("error: build.yml: cannot find the CHANGED=$(jq ...) matrix expression", file=sys.stderr); sys.exit(1)
d = lambda c: {"digest": "sha256:" + c * 64}
img = lambda **kw: {"kind": "build", "source": "s", "toolchain": "t", "base": "b", "caSource": "c", "arches": ["amd64"], **kw}
pkg = {"kind": "package", "base": "b", "packages": {"repo": "r"}, "arches": ["amd64"]}
nat = {"kind": "native", "source": "s3", "builder": "u", "base": "b", "arches": ["amd64"]}
py = {"kind": "native", "builder": "u", "base": "b", "arches": ["amd64"], "native": {"language": "python", "lock": {"sha256": "a" * 64}}}
base = {"sources": {"s": {"commit": "1" * 40}, "s2": {"commit": "2" * 40},
                    "s3": {"commit": "3" * 40, "archive": {"sha256": "a" * 64}}},
        "toolchains": {"t": {"amd64": d("a")}},
        "bases": {"b": {"amd64": d("a")}, "c": {"amd64": d("a")}, "u": {"amd64": d("a")}},
        "packageRepos": {"r": {"amd64": {"signerFileSha256": "a" * 64}}, "r2": {"amd64": {"signerFileSha256": "b" * 64}}},
        "images": {"one": img(), "two": img(), "other": img(source="s2"), "pkg": pkg, "nat": nat, "py": py,
                   "mirror": {"kind": "mirror", "variants": {"v": d("a")}}}}
def changed(mut):
    head = json.loads(json.dumps(base)); mut(head)
    out = subprocess.run(['jq', '-c', '--argjson', 'base', json.dumps(base), prog],
                         input=json.dumps(head), capture_output=True, text=True, check=True).stdout
    return sorted({x['service'] for x in json.loads(out)})
cases = {
    "toolchain + one image entry": (lambda h: (h['toolchains']['t'].update(amd64=d("b")), h['images']['one'].update(note="x")),
                                    ["one", "other", "two"]),
    "base only":                   (lambda h: h['bases']['b'].update(amd64=d("b")), ["nat", "one", "other", "pkg", "py", "two"]),
    "native builder only":         (lambda h: h['bases']['u'].update(amd64=d("b")), ["nat", "py"]),
    "python lock pin only":        (lambda h: h['images']['py']['native']['lock'].update(sha256="b" * 64), ["py"]),
    "native archive only":         (lambda h: h['sources']['s3']['archive'].update(sha256="b" * 64), ["nat"]),
    "CA donor only":               (lambda h: h['bases']['c'].update(amd64=d("b")), ["one", "other", "two"]),
    "one source only":             (lambda h: h['sources']['s2'].update(commit="3" * 40), ["other"]),
    "package repo key only":       (lambda h: h['packageRepos']['r']['amd64'].update(signerFileSha256="c" * 64), ["pkg"]),
    "unused package repo only":    (lambda h: h['packageRepos']['r2']['amd64'].update(signerFileSha256="c" * 64), []),
    "nothing":                     (lambda h: None, []),
}
bad = False
for name, (mut, want) in cases.items():
    got = changed(mut)
    if got != want:
        print(f"error: build.yml matrix, {name}: rebuilds {got}, want {want}", file=sys.stderr); bad = True
if not bad:
    print("  %-52s %s" % ("build matrix follows source/builder/toolchain/base/repo refs", "OK"))
sys.exit(1 if bad else 0)
PY3

# --- 12. No per-artifact glob over a pattern download ---------------------
# download-artifact unpacks ONE artifact that matches `pattern:` straight into
# `path:`, and several into `path/<artifact-name>/`. A `dir/*/file` glob sees
# only the second shape: PR #63 had one review leg, a signed PASS, and a red
# review/cve-policy that said no verdict was produced. Find files with a
# bounded `find -maxdepth 2` instead; scripts/test-artifact-summaries.sh runs
# the summaries against zero, one and many artifacts.
HITS=$(grep -rnE '[A-Za-z0-9_.-]+/\*/[A-Za-z0-9_.-]+\.json' "$WF" | grep -vE ':[[:space:]]*#' || true)
if [[ -n "$HITS" ]]; then
  err "per-artifact glob over a download; it misses the single-artifact case (use find -maxdepth 2):"
  echo "$HITS" >&2
else
  ok "no per-artifact glob over a pattern download"
fi

# --- 13. The private source credential reaches one step only (ADR-013) ----
# PRIVATE_SOURCE_READ_TOKEN reads private infrashift repositories. It may
# appear in exactly one place: the `env:` of build.yml's "Fetch the private
# source" step, which runs only scripts/fetch-private.sh and only for a leg the
# classify step found private. Never in a job or workflow env, never in the
# build step that runs the source's smoke tests, never in another workflow.
python3 - <<'PY4' || fail=1
import glob, sys, yaml
SECRET = 'secrets.PRIVATE_SOURCE_READ_TOKEN'
bad = []
hits = []
for f in sorted(glob.glob('.github/workflows/*.yml')):
    raw = open(f).read()
    n = raw.count(SECRET)
    d = yaml.safe_load(raw) or {}
    if SECRET in yaml.dump(d.get('env') or {}):
        bad.append(f"{f}: the credential is in the workflow env")
    for jname, job in (d.get('jobs') or {}).items():
        if SECRET in yaml.dump(job.get('env') or {}):
            bad.append(f"{f}:{jname}: the credential is in the job env")
        for st in job.get('steps') or []:
            dumped = yaml.dump(st)
            if 'fetch-private.sh' in (st.get('run') or '') or SECRET in dumped:
                hits.append((f, jname, st))
    if n and not hits:
        bad.append(f"{f}: names the credential outside any step")
if len(hits) != 1:
    bad.append(f"expected exactly one step with the private source credential or fetch-private.sh, found {len(hits)}")
else:
    f, jname, st = hits[0]
    env = st.get('env') or {}
    if f != '.github/workflows/build.yml' or jname != 'build-and-audit':
        bad.append(f"{f}:{jname}: the private fetch belongs to build.yml:build-and-audit")
    if env.get('PRIVATE_SOURCE_READ_TOKEN') != '${{ ' + SECRET + ' }}':
        bad.append(f"{f}:{jname}: the fetch step must pass the credential as env PRIVATE_SOURCE_READ_TOKEN")
    if (st.get('run') or '').strip() != './scripts/fetch-private.sh "$SERVICE"':
        bad.append(f"{f}:{jname}: the fetch step must run only ./scripts/fetch-private.sh \"$SERVICE\"")
    if (st.get('if') or '').strip() != "steps.source.outputs.private == 'true'":
        bad.append(f"{f}:{jname}: the fetch step must run only when steps.source.outputs.private == 'true'")
    total = sum(open(x).read().count(SECRET) for x in glob.glob('.github/workflows/*.yml'))
    if total != 1:
        bad.append(f"the credential is named {total} times across the workflows; exactly once is allowed")
for b in bad:
    print(f"error: {b}", file=sys.stderr)
if not bad:
    print("  %-52s %s" % ("private source credential in one step only", "OK"))
sys.exit(1 if bad else 0)
PY4

[[ "$fail" -eq 0 ]] && echo "OK: workflow lint passed"
exit "$fail"

#!/usr/bin/env bash
# Run fetch() of install-tools.sh against a local HTTP server. The function is
# extracted from the script, not copied, so this tests the code that runs.
#
# Why this exists: fetch() gave up on a 503 after 6 seconds, and that failed
# three builds of #80 on 2026-12-27. These cases pin both halves of the retry:
# a longer run of 503 recovers, and a 404 (a wrong pin) still fails at once.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TMP="$(mktemp -d)"
SERVER=''
cleanup() { [[ -z "$SERVER" ]] || kill "$SERVER" 2>/dev/null || true; rm -rf "$TMP"; }
trap cleanup EXIT

fail() { echo "error: test-tool-download: $*" >&2; exit 1; }

sed -n '/^fetch() {$/,/^}$/p' "$HERE/install-tools.sh" > "$TMP/fetch.sh"
grep -q 'curl ' "$TMP/fetch.sh" || fail "found no fetch() in install-tools.sh"

# Each path answers with its fault for the first N requests, then with 200.
# Each request adds one line to a file, so a case can count the requests.
cat > "$TMP/server.py" <<'EOF'
import collections, http.server, os, sys
tmp = sys.argv[1]
FAULTS = {'/busy': (503, 4), '/missing': (404, 10**6), '/drop': (None, 1)}
seen = collections.Counter()

class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass
    def do_GET(self):
        seen[self.path] += 1
        with open(tmp + '/requests' + self.path.replace('/', '-'), 'a') as f:
            f.write('x\n')
        code, times = FAULTS[self.path]
        if seen[self.path] > times:
            code = 200
        if code is None:  # close with no reply: curl exit 52
            self.close_connection = True
            return
        body = b'payload' if code == 200 else b'error page'
        self.send_response(code)
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        self.wfile.write(body)

server = http.server.ThreadingHTTPServer(('127.0.0.1', 0), Handler)
with open(tmp + '/port.new', 'w') as f:
    f.write(str(server.server_port))
os.rename(tmp + '/port.new', tmp + '/port')
server.serve_forever()
EOF
python3 "$TMP/server.py" "$TMP" & SERVER=$!
for _ in $(seq 1 50); do [[ -s "$TMP/port" ]] && break; sleep 0.1; done
[[ -s "$TMP/port" ]] || fail "the local server did not start"
URL="http://127.0.0.1:$(<"$TMP/port")"

run_case() { # <path> <expected exit> <expected requests> <description>
  local rc=0 n
  # shellcheck source=/dev/null
  (. "$TMP/fetch.sh"; no_proxy='*' fetch -o "$TMP/out-$1" "$URL/$1") 2>"$TMP/err-$1" || rc=$?
  n=$(wc -l < "$TMP/requests-$1")
  [[ "$rc" -eq "$2" ]] || fail "$4: exit ${rc}, expected $2"
  [[ "$n" -eq "$3" ]] || fail "$4: ${n} request(s), expected $3"
  if [[ "$2" -eq 0 ]]; then
    [[ "$(<"$TMP/out-$1")" == payload ]] || fail "$4: the file is not the payload"
  fi
  echo "ok: $4"
}

# The cases wait on their own backoff, so run them at the same time.
run_case busy 0 5 "a 503 four times, then 200, recovers" & a=$!
run_case missing 22 1 "a 404 fails on the first request" & b=$!
run_case drop 0 2 "a connection that closes with no reply recovers" & c=$!
bad=0
for pid in "$a" "$b" "$c"; do wait "$pid" || bad=1; done
[[ "$bad" -eq 0 ]] || exit 1
echo "test-tool-download: all cases passed"

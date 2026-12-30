#!/usr/bin/env bash
# The npm launcher's download, the cases a person meets once and cannot easily
# reproduce: it leaves no partial download in its cache when it is interrupted or
# killed, and on a musl Linux it says to use the container instead of fetching a
# glibc build that cannot run. Linux and macOS (the Windows launcher is covered by
# the CI step that runs it there).
#
#   npm/test/launcher_test.sh sigil-<platform>.tar.gz     # the build, as a release names it
#
# Needs node, curl and python3; the musl case runs where docker can run node:24-alpine.
set -euo pipefail
archive="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"
here="$(cd "$(dirname "$0")/.." && pwd)"
a="$(basename "$archive")"
tmp="$(mktemp -d)"
server=""
trap 'if [ -n "$server" ]; then kill "$server" 2>/dev/null || true; fi; rm -rf "$tmp"' EXIT
fail() { echo "::error::launcher: $*"; exit 1; }

cp -r "$here" "$tmp/pkg"
(cd "$tmp/pkg" && npm version 9.9.9 --no-git-tag-version >/dev/null)
mkdir -p "$tmp/mirror"
cp "$archive" "$tmp/mirror/"
(cd "$tmp/mirror" && { sha256sum "$a" 2>/dev/null || shasum -a 256 "$a"; } > "$a.sha256")
launch() { SIGIL_COMPILER_CACHE="$tmp/cache" SIGIL_COMPILER_DOWNLOAD_BASE="$1" node "$tmp/pkg/bin/sigil.js" version; }
leftovers() { find "$tmp/cache/9.9.9" -maxdepth 1 -name 'download-*' 2>/dev/null; }

# 1. A download whose launcher was killed outright is removed by the next one.
dead="$(sh -c 'echo $$')"
mkdir -p "$tmp/cache/9.9.9"
echo partial > "$tmp/cache/9.9.9/download-$dead.tar.gz"
launch "file://$tmp/mirror" > /dev/null
[ -z "$(leftovers)" ] || fail "a dead launcher's partial download was kept: $(leftovers)"
echo "ok  a dead launcher's partial download is removed"

# 2. Ctrl-C in the middle of a download leaves nothing behind. The server sends the
# first bytes of the archive and then stalls, so the download is under way when the
# interrupt comes.
rm -rf "$tmp/cache"
cat > "$tmp/stall.py" <<'PY'
import http.server, sys, time
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_response(200)
        self.send_header("Content-Length", "100000000")
        self.end_headers()
        self.wfile.write(b"\x1f\x8b" + b"\0" * 65536)
        self.wfile.flush()
        time.sleep(120)
    def log_message(self, *a):
        pass
s = http.server.ThreadingHTTPServer(("127.0.0.1", 0), H)
print(s.server_address[1], flush=True)
s.serve_forever()
PY
python3 "$tmp/stall.py" > "$tmp/port" &
server=$!
for _ in $(seq 1 50); do [ -s "$tmp/port" ] && break; sleep 0.2; done
port="$(cat "$tmp/port")"
set -m
launch "http://127.0.0.1:$port" > /dev/null 2>&1 &
job=$!
set +m
for _ in $(seq 1 100); do [ -n "$(leftovers)" ] && break; sleep 0.2; done
[ -n "$(leftovers)" ] || fail "the download never started"
kill -INT -- "-$job"
wait "$job" 2>/dev/null || true
[ -z "$(leftovers)" ] || fail "an interrupted download was kept: $(leftovers)"
echo "ok  an interrupted download is removed"

# 3. musl: the container, not a glibc build that fails to start.
alpine=false
if [ "$(uname -s)" = Linux ] && command -v docker >/dev/null; then
  { docker image inspect node:24-alpine >/dev/null 2>&1 || docker pull -q node:24-alpine >/dev/null 2>&1; } && alpine=true
fi
if [ "$alpine" = true ]; then
  rc=0
  out="$(docker run --rm -v "$tmp/pkg:/pkg:ro" -v "$tmp/mirror:/mirror:ro" \
           -e SIGIL_COMPILER_DOWNLOAD_BASE=file:///mirror -e SIGIL_COMPILER_CACHE=/tmp/cache \
           node:24-alpine node /pkg/bin/sigil.js version 2>&1)" || rc=$?
  echo "$out"
  [ "$rc" = 1 ] || fail "on musl the launcher exited $rc, not 1"
  grep -q "musl" <<<"$out" || fail "on musl the launcher did not say why it cannot run"
  grep -q "ghcr.io/sigilagent/sigil" <<<"$out" || fail "on musl the launcher did not name the container image"
  echo "ok  musl is refused, pointing at the container image"
else
  echo "--  musl: skipped (no docker, or not Linux)"
fi

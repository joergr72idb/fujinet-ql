#!/bin/sh
# Phase 1 test, all automatic: the QL (sQLux, headless) runs ql/fntest, which talks FujiBus over
# ser2 -> virtual cable (tools/ptybridge.py) -> FujiNet-PC (RS232) -> the test servers.
#
#   tools/test.sh            -> build/shot.png (the QL screen), build/logs/: line.log (every byte on
#                               the serial line, both directions), fujinet-pc.log, servers.log, shot.log
#
# Needs: tools/fujinet-pc.sh build (once), the QL kit in $DEV (default ../development-kit-ql-and-fujinet).
set -e
K="$(cd "$(dirname "$0")/.." && pwd)"
DEV="${DEV:-$K/../development-kit-ql-and-fujinet}"
B="$K/build"; L="$B/logs"
FRAMES=${FRAMES:-1500}
WEB_PORT=${WEB_PORT:-8011}
mkdir -p "$L"

make -s -C "$K" ql
pids=""
cleanup() { for p in $pids; do kill "$p" 2>/dev/null || true; done; wait 2>/dev/null || true; }
trap cleanup EXIT INT TERM

python3 -I "$K/tools/ptybridge.py" "$B/pty" "$L/line.log" > "$L/ptybridge.log" 2>&1 & pids="$pids $!"
python3 -I "$K/tools/test_servers.py" > "$L/servers.log" 2>&1 & pids="$pids $!"
for i in $(seq 50); do [ -e "$B/pty/fujinet" ] && break; sleep 0.1; done
[ -e "$B/pty/fujinet" ] || { echo "ptybridge did not start - $L/ptybridge.log"; exit 1; }

WEB_PORT=$WEB_PORT "$K/tools/fujinet-pc.sh" run "$B/pty/fujinet" > "$L/fujinet-pc.log" 2>&1 & pids="$pids $!"
for i in $(seq 60); do
    curl -s -o /dev/null "http://127.0.0.1:$WEB_PORT/" && break; sleep 0.5
done
curl -s -o /dev/null "http://127.0.0.1:$WEB_PORT/" || { echo "FujiNet-PC did not come up - $L/fujinet-pc.log"; exit 1; }

make -s -C "$DEV" shot SER2="$B/pty/ql" DIR="$B/ql" FRAMES="$FRAMES" \
    KEYS="wait 100; type exec_w win1_fntest; key RETURN" > /dev/null
cp "$DEV/build/shot.png" "$B/shot.png"
cp "$DEV/build/logs/shot.log" "$L/shot.log"
echo "screen: build/shot.png, serial line: build/logs/line.log"
grep -E 'echo|http' "$L/servers.log" | head -5 || true

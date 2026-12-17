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

[ "${TEST:-fntest}" = quest ] || make -s -C "$K" ql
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

# PORT=ser2 (default, phase 1): FujiBus over ser2. PORT=rom (phase 2): the ROM-port board as an sQLux
# model (tools/sqlux.sh build): the ROM build/fnrom.rom in the port, the byte stream on the same cable;
# the programs built for the port (fntestp, fnsrvp), and no LBYTES - the ROM links the driver.
P=""; LINK='type a=respr(2048):lbytes win1_fndrv_bin,a:call a; key RETURN; wait 30;'
if [ "${PORT:-ser2}" = rom ]; then
    [ -x "$B/sqlux-build/sqlux" ] || { echo "no patched sQLux - tools/sqlux.sh build"; exit 1; }
    export SQLUX="$B/sqlux-build/sqlux" ROM="$B/fnrom.rom" INI_EXTRA="FUJINET = $B/pty/ql"
    SER2_DEV=""; P=p; LINK=""
    SRV=""      # the ROM's scheduler task is the physical layer: no fnsrv job
else
    SER2_DEV="$B/pty/ql"
    SRV="type exec win1_fnsrv; key RETURN; wait 100;"
fi

# TEST=fntest (default): the C test program. TEST=driver: the device driver from SuperBASIC.
# TEST=basic (PORT=rom): the ROM's SuperBASIC keywords FN_INFO, FN_GET, FN_LINK.
case "${TEST:-fntest}" in
fntest) KEYS="wait 100; type exec_w win1_fntest$P; key RETURN" ;;
driver) KEYS="wait 100; $LINK shot 1-linked;"
        KEYS="$KEYS type exec win1_fnsrv$P; key RETURN; wait 100; shot 2-fnsrv;"
        KEYS="$KEYS"' type open#3,"n1_tcp://127.0.0.1:6801/":print#3,"HELLO VIA N1_":input#3,a$:print a$:close#3; key RETURN; wait 100;'
        KEYS="$KEYS"' type open_in#4,"n2_http://127.0.0.1:6802/hello.txt":input#4,b$:print b$:close#4; key RETURN'
        FRAMES=${FRAMES_DRIVER:-2600} ;;
basic)  [ -n "$P" ] || { echo "TEST=basic needs PORT=rom (the keywords are in the board's ROM)"; exit 2; }
        rm -f "$B/ql/big_txt" "$B/ql/hello_txt"
        KEYS="wait 100; type fn_info; key RETURN; wait 20;"
        KEYS="$KEYS"' type open_in#4,"n2_http://127.0.0.1:6802/hello.txt":fn_info#1:close#4:print "link",fn_link; key RETURN; wait 60;'
        KEYS="$KEYS"' type fn_get "http://127.0.0.1:6802/hello.txt"; key RETURN; wait 150;'
        KEYS="$KEYS"' type fn_get "n3_http://127.0.0.1:6802/big.txt","win1_big_txt"; key RETURN; wait 600;'
        KEYS="$KEYS"' type fn_get "http://127.0.0.1:6802/nothere.txt"; key RETURN; wait 150; shot 1-keywords;'
        KEYS="$KEYS"' type print "!": open_in#5,"n4_http://127.0.0.1:6802/nothere.txt": input#5,a$; key RETURN; wait 150;'
        KEYS="$KEYS"' type f$="win1_hello_txt": fn_get "http://127.0.0.1:6802/hello.txt",f$,5; key RETURN; wait 150;'
        KEYS="$KEYS"' type fn_get "n1_tcp://127.0.0.1:6801/",2: print "timeout?"; key RETURN; wait 300;'
        KEYS="$KEYS"' type fn_info; key RETURN; wait 50'
        FRAMES=${FRAMES_BASIC:-4500} ;;
quest)  # Quest of the Four's QL client (its Makefile: make shot): QLDIR holds quest, fndrv_bin, fnsrv, fnsrvp.
        # PROG=name runs another client program from QLDIR the same way (e.g. Retro Weather's weather).
        KEYS="wait 100; $LINK $SRV type exec_w win1_${PROG:-quest}; key RETURN;"
        KEYS="$KEYS ${QUEST_KEYS:-}" ;;
*) echo "TEST: fntest, driver, basic or quest"; exit 2 ;;
esac
# RUN=1 with TEST=quest: the emulator in a window to play (the same setup, the lines typed at boot).
# RUN=1 with TEST=basic: the board in a window to try the keywords (FN_INFO typed at boot)
if [ -n "${RUN:-}" ] && [ "$TEST" = basic ]; then
    echo "sQLux is starting - close its window to stop everything"
    echo "try: FN_INFO / FN_GET \"http://127.0.0.1:6802/big.txt\" / FN_GET \"http://127.0.0.1:6802/hello.txt\",\"win1_h_txt\" / PRINT FN_LINK"
    make -s -C "$DEV" run DIR="${QLDIR:-$B/ql}" BOOT="fn_info" > "$L/run.log" 2>&1
    exit 0
fi
if [ -n "${RUN:-}" ] && [ "$TEST" = quest ]; then
    echo "sQLux is starting - close its window to stop everything"
    if [ -n "$P" ]; then BOOT="exec_w win1_${PROG:-quest}"
    else BOOT="a=respr(2048):lbytes win1_fndrv_bin,a:call a:exec win1_fnsrv:exec_w win1_${PROG:-quest}"; fi
    make -s -C "$DEV" run SER2="$SER2_DEV" DIR="$QLDIR" BOOT="$BOOT" > "$L/run.log" 2>&1
    exit 0
fi
# make expands $ in command-line variables: double it
KEYS=$(printf '%s' "$KEYS" | sed 's/\$/$$/g')
make -s -C "$DEV" shot SER2="$SER2_DEV" DIR="${QLDIR:-$B/ql}" FRAMES="$FRAMES" KEYS="$KEYS" > /dev/null
rm -f "$B"/shot-*.png
for f in "$DEV"/build/shot-*.png; do [ -e "$f" ] && cp "$f" "$B/"; done
cp "$DEV/build/shot.png" "$B/shot.png"
cp "$DEV/build/logs/shot.log" "$L/shot.log"
echo "screen: build/shot.png, serial line: build/logs/line.log"
grep -E 'echo|http' "$L/servers.log" | head -5 || true
if [ "${TEST:-}" = basic ]; then     # FN_GET's file, byte for byte
    if curl -s http://127.0.0.1:6802/big.txt | cmp -s - "$B/ql/big_txt"; then echo "FN_GET file OK"
    else echo "FN_GET file differs: $B/ql/big_txt"; exit 1; fi
    if curl -s http://127.0.0.1:6802/hello.txt | cmp -s - "$B/ql/hello_txt"; then echo "FN_GET with a timeout OK"
    else echo "FN_GET with a timeout: $B/ql/hello_txt differs"; exit 1; fi
fi

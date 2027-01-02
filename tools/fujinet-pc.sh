#!/bin/sh
# FujiNet-PC for the QL work: fujinet-firmware (unmodified) built as RS232. The QL talks FujiBus
# (SLIP-framed packets) to it over a serial line - in the emulator a pty pair (tools/ptybridge.py).
#
#   tools/fujinet-pc.sh build            clone fujinet-firmware at $FUJINET_REV and build it (~15 min), or take the
#                                        same build from a folder next to this one (or in $FUJINET_PC_FROM)
#   tools/fujinet-pc.sh run DEV [BAUD]   start it on serial device DEV (default baud 115200),
#                                        web interface on 127.0.0.1:$WEB_PORT
#
# Everything goes into build/ (not in git). build.sh -y installs its Python parts into build/venv-fujinet.
set -e
K="$(cd "$(dirname "$0")/.." && pwd)"
B="$K/build"
FUJINET_REV=${FUJINET_REV:-488e9f329}      # the revision fujinet-cpc tested (2026-11-29)
WEB_PORT=${WEB_PORT:-8011}                 # fujinet-cpc's FujiNet-PC uses 8010

no_boip() {   # no BoIP (the serial line is the bus), no CONFIG boot disk
    sed -i.bak -e '/^\[BOIP\]/,/^\[/ s/^enabled=.*/enabled=0/' \
               -e 's/^configenabled=.*/configenabled=0/' "$B/fujinet-pc/fnconfig.ini"
    rm -f "$B/fujinet-pc/fnconfig.ini.bak"
}

case "$1" in
build)
    mkdir -p "$B/src" "$B/logs"
    if [ ! -x "$B/fujinet-pc/fujinet" ]; then
        for other in "${FUJINET_PC_FROM:-$K/..}"/*/build; do
            src="$other/src/fujinet-firmware"
            if [ -x "$other/fujinet-pc/fujinet" ] && [ -d "$src/.git" ] &&
               [ "$(git -C "$src" rev-parse --short=9 HEAD)" = "$FUJINET_REV" ] && grep -q RS232 "$src/build/CMakeCache.txt" 2>/dev/null; then
                echo "taking FujiNet-PC (RS232, $FUJINET_REV) from $other"
                rm -rf "$B/fujinet-pc"; cp -R "$other/fujinet-pc" "$B/fujinet-pc.new" && mv "$B/fujinet-pc.new" "$B/fujinet-pc"
                no_boip; echo "done: build/fujinet-pc"; exit 0
            fi
        done
    fi
    S="$B/src/fujinet-firmware"
    [ -d "$S" ] || git clone -q https://github.com/FujiNetWIFI/fujinet-firmware.git "$S"
    git -C "$S" fetch -q origin
    git -C "$S" checkout -q "$FUJINET_REV"
    git -C "$S" submodule update -q --init --recursive
    echo "building FujiNet-PC (RS232) at $FUJINET_REV, log: build/logs/fujinet-pc.log"
    # build.sh starts cmake with one job only
    CMAKE_BUILD_PARALLEL_LEVEL=${CMAKE_BUILD_PARALLEL_LEVEL:-$(getconf _NPROCESSORS_ONLN)}; export CMAKE_BUILD_PARALLEL_LEVEL
    ( cd "$S" && ./build.sh -c -y -p RS232 -V "$B/venv-fujinet" ) >"$B/logs/fujinet-pc.log" 2>&1
    if [ -d "$B/fujinet-pc" ]; then        # keep the settings and SD card of an earlier install
        cp "$S/build/dist/fujinet" "$B/fujinet-pc/"
        cp -R "$S/build/dist/data/." "$B/fujinet-pc/data/"
    else
        cp -R "$S/build/dist" "$B/fujinet-pc"
    fi
    no_boip
    echo "done: build/fujinet-pc"
    ;;
run)
    [ -x "$B/fujinet-pc/fujinet" ] || { echo "not built yet: tools/fujinet-pc.sh build" >&2; exit 1; }
    DEV=${2:?usage: tools/fujinet-pc.sh run DEV [BAUD]}
    BAUD=${3:-115200}
    cd "$B/fujinet-pc"
    # the last [Serial] section wins in FujiNet's parser
    cp fnconfig.ini fnconfig-serial.ini
    printf '\n[Serial]\nport=%s\nbaud=%s\n' "$DEV" "$BAUD" >> fnconfig-serial.ini
    echo "FujiNet-PC on $DEV ($BAUD baud), web interface on :$WEB_PORT"
    exec ./fujinet -u "http://127.0.0.1:$WEB_PORT" -c fnconfig-serial.ini
    ;;
*)
    sed -n '2,11p' "$0"; exit 2 ;;
esac

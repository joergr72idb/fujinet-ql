#!/bin/sh
# The sQLux with the FujiNet ROM-port board (phase 2, docs/romport.md): the QL kit's sQLux source at the
# kit's SQLUX_REV, the kit's qlshot patch, then emulator/sqlux-fujinet-rom.patch. No network: the source
# and its submodules come from the kit's src/sQLux.
#
#   tools/sqlux.sh build     -> build/sqlux-build/sqlux (make test-rom, make test-rom-driver use it)
#
# The board: FUJINET = <serial device> in sqlux.ini; its registers answer at $FE00-$FFFF, ROMPORT = the
# board's ROM (build/fnrom.rom). To change the model: edit build/src/sQLux, then
#   git -C build/src/sQLux add -N fnrom.c fnrom.h && git -C build/src/sQLux diff > emulator/sqlux-fujinet-rom.patch
set -e
K="$(cd "$(dirname "$0")/.." && pwd)"
DEV="${DEV:-$K/../development-kit-ql-and-fujinet}"
S="$K/build/src/sQLux"
case "${1:-}" in
build)
    REV=$(sed -n 's/^SQLUX_REV=\([0-9a-f]*\).*/\1/p' "$DEV/tools/setup-linux.sh")
    [ -d "$DEV/src/sQLux" ] || { echo "the QL kit's sQLux source is missing: $DEV/src/sQLux (its tools/setup-linux.sh)"; exit 1; }
    rm -rf "$S" && mkdir -p "$K/build/src"
    git clone -q "$DEV/src/sQLux" "$S"
    git -C "$S" checkout -q "$REV"
    for m in sdl-gpu sds args inih; do rm -rf "${S:?}/$m"; cp -a "$DEV/src/sQLux/$m" "$S/$m"; rm -f "$S/$m/.git"; done
    git -C "$S" apply "$DEV/tools/patches/sqlux-qlshot.patch"
    cp "$DEV/tools/qlshot.c" "$S/src/"
    git -C "$S" add -A
    git -C "$S" -c user.name=base -c user.email=base@local commit -q -m "base: the kit's sQLux"
    git -C "$S" apply "$K/emulator/sqlux-fujinet-rom.patch"
    cmake -S "$S" -B "$K/build/sqlux-build" -G Ninja -DCMAKE_BUILD_TYPE=Release \
        -DSDL2_DIR="$DEV/tools/cmake" > "$K/build/sqlux-cmake.log" 2>&1
    cmake --build "$K/build/sqlux-build" > "$K/build/sqlux-build.log" 2>&1 || { tail -20 "$K/build/sqlux-build.log"; exit 1; }
    ls -l "$K/build/sqlux-build/sqlux"
    ;;
*)  sed -n '2,10p' "$0"; exit 2 ;;
esac

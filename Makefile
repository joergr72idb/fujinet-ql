# fujinet-ql - FujiNet for the Sinclair QL. The QL programs are built with the QL kit:
# DEV = ../development-kit-ql-and-fujinet (xtc68 + C68, vasm, sQLux).
DEV  ?= $(CURDIR)/../development-kit-ql-and-fujinet
QCC  := $(DEV)/opt/xtc68/bin/qcc
export PATH := $(DEV)/opt/xtc68/bin:$(PATH)

.PHONY: ql test test-driver test-rom test-rom-driver test-rom-basic run-rom clean
.DELETE_ON_ERROR:
VASM := $(DEV)/opt/vasm/vasmm68k_mot

ql: build/ql/fntest build/ql/fndrv_bin build/ql/fnsrv build/ql/fnsrvp build/ql/fntestp build/fnrom.rom

# phase 2: the ROM of the ROM-port board, and the programs built for the port (-DFB_ROMPORT)
build/fnrom.rom: ql/fnrom.asm ql/fndrv.asm
	mkdir -p build
	$(VASM) -quiet -Fbin -m68000 -Iql -o $@ $<

build/ql/fnsrvp: ql/fnsrv.c ql/fnq.s ql/fujibus.c ql/fujibus.h
	mkdir -p build/ql
	$(QCC) -O -Iql -DFB_ROMPORT -o $@ ql/fnsrv.c ql/fujibus.c ql/fnq.s

build/ql/fntestp: ql/fntest.c ql/fujibus.c ql/fujibus.h
	mkdir -p build/ql
	$(QCC) -O -Iql -DFB_ROMPORT -o $@ ql/fntest.c ql/fujibus.c

build/ql/fntest: ql/fntest.c ql/fujibus.c ql/fujibus.h
	mkdir -p build/ql
	$(QCC) -O -Iql -o $@ ql/fntest.c ql/fujibus.c

build/ql/fndrv_bin: ql/fndrv.asm
	mkdir -p build/ql
	$(VASM) -quiet -Fbin -m68000 -o $@ $<

build/ql/fnsrv: ql/fnsrv.c ql/fnq.s ql/fujibus.c ql/fujibus.h
	mkdir -p build/ql
	$(QCC) -O -Iql -o $@ ql/fnsrv.c ql/fujibus.c ql/fnq.s

test: ql
	tools/test.sh

test-driver: ql
	TEST=driver tools/test.sh

# phase 2: the same tests through the ROM-port board model (tools/sqlux.sh build, once)
test-rom: ql
	PORT=rom tools/test.sh

test-rom-driver: ql
	PORT=rom TEST=driver tools/test.sh

test-rom-basic: ql
	PORT=rom TEST=basic tools/test.sh

# the board in a window, with FujiNet-PC and the test servers: try the keywords
run-rom: ql
	PORT=rom TEST=basic RUN=1 tools/test.sh

clean:
	rm -rf build/ql build/shot.png build/fnrom.rom

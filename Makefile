# fujinet-ql - FujiNet for the Sinclair QL. The QL programs are built with the QL kit:
# DEV = ../development-kit-ql-and-fujinet (xtc68 + C68, vasm, sQLux).
DEV  ?= $(CURDIR)/../development-kit-ql-and-fujinet
QCC  := $(DEV)/opt/xtc68/bin/qcc
export PATH := $(DEV)/opt/xtc68/bin:$(PATH)

.PHONY: ql test test-driver clean
.DELETE_ON_ERROR:
VASM := $(DEV)/opt/vasm/vasmm68k_mot

ql: build/ql/fntest build/ql/fndrv_bin build/ql/fnsrv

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

clean:
	rm -rf build/ql build/shot.png

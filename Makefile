# fujinet-ql - FujiNet for the Sinclair QL. The QL programs are built with the QL kit:
# DEV = ../development-kit-ql-and-fujinet (xtc68 + C68, sQLux); GNU as for the 68000 from apt
# (binutils-m68k-linux-gnu; macOS: Homebrew's m68k-elf-binutils) for the driver and the ROM, as in the kit since v1.1.
DEV  ?= $(CURDIR)/../development-kit-ql-and-fujinet
QCC  := $(DEV)/opt/xtc68/bin/qcc
export PATH := $(DEV)/opt/xtc68/bin:$(PATH)

.PHONY: ql test test-driver test-rom test-rom-driver test-rom-basic run-rom clean
.DELETE_ON_ERROR:
M68K := $(if $(filter Darwin,$(shell uname -s)),m68k-elf,m68k-linux-gnu)
M68K_AS      ?= $(M68K)-as
M68K_OBJCOPY ?= $(M68K)-objcopy

ql: build/ql/fntest build/ql/fndrv_bin build/ql/fnsrv build/ql/fnsrvp build/ql/fntestp build/fnrom.rom

# phase 2: the ROM of the ROM-port board, and the programs built for the port (-DFB_ROMPORT)
# the ROM must end below $3E00: the board's registers are at $FE00 (GNU as cannot test it in .if)
build/fnrom.rom: ql/fnrom.s ql/fndrv.s
	mkdir -p build
	$(M68K_AS) -m68000 -Iql -o build/fnrom.o $<
	$(M68K_OBJCOPY) -O binary build/fnrom.o $@
	@[ $$(wc -c < $@) -le $$((0x3e00)) ] || { echo "the ROM reaches the board's registers at \$$FE00"; rm -f $@; exit 1; }

build/ql/fnsrvp: ql/fnsrv.c ql/fnq.s ql/fujibus.c ql/fujibus.h
	mkdir -p build/ql
	$(QCC) -O -Iql -DFB_ROMPORT -o $@ ql/fnsrv.c ql/fujibus.c ql/fnq.s

build/ql/fntestp: ql/fntest.c ql/fujibus.c ql/fujibus.h
	mkdir -p build/ql
	$(QCC) -O -Iql -DFB_ROMPORT -o $@ ql/fntest.c ql/fujibus.c

build/ql/fntest: ql/fntest.c ql/fujibus.c ql/fujibus.h
	mkdir -p build/ql
	$(QCC) -O -Iql -o $@ ql/fntest.c ql/fujibus.c

build/ql/fndrv_bin: ql/fndrv.s
	mkdir -p build/ql
	$(M68K_AS) -m68000 -o build/ql/fndrv.o $<
	$(M68K_OBJCOPY) -O binary build/ql/fndrv.o $@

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
	rm -rf build/ql build/shot.png build/fnrom.rom build/fnrom.o

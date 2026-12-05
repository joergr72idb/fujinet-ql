# fujinet-ql - FujiNet for the Sinclair QL. The QL programs are built with the QL kit:
# DEV = ../development-kit-ql-and-fujinet (xtc68 + C68, vasm, sQLux).
DEV  ?= $(CURDIR)/../development-kit-ql-and-fujinet
QCC  := $(DEV)/opt/xtc68/bin/qcc
export PATH := $(DEV)/opt/xtc68/bin:$(PATH)

.PHONY: ql test clean
ql: build/ql/fntest

build/ql/fntest: ql/fntest.c ql/fujibus.c ql/fujibus.h
	mkdir -p build/ql
	$(QCC) -O -o $@ ql/fntest.c ql/fujibus.c

test: ql
	tools/test.sh

clean:
	rm -rf build/ql build/shot.png

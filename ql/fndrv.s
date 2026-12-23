| fndrv.s - QDOS device driver N1_ .. N8_ for FujiNet (access layer). objcopy -O binary.
| GNU as syntax (m68k-linux-gnu-as, apt: binutils-m68k-linux-gnu): registers %d0/%a0, | comments,
| 0x hex, local labels as <routine>.<name>. Translated from vasm's Motorola syntax on 2026-12-23 by
| tools/vasm2gas.py; the binary is the same as vasm's except equivalent CMPI/CMP-style encodings
| (tools/equivcheck.py).
|
| Load and link it from SuperBASIC (no Toolkit II needed):
|     a=RESPR(2048): LBYTES win1_fndrv_bin,a: CALL a
| then start the physical layer (phase 1: the helper job, ql/fnsrv.c):
|     EXEC win1_fnsrv
| and use it like any serial device:
|     OPEN #3,"n1_tcp://host:port/": PRINT #3,"hello": INPUT #3,a$: CLOSE #3
|     OPEN_IN #4,"n2_http://host/file.txt": INPUT #4,a$: CLOSE #4
|
| Device name: n<unit>_<url>, unit 1-8 = FujiNet's N1:-N8: (device $71-$78). The URL goes to FujiNet as
| "N<unit>:<url>" with the scheme in upper case. The open mode follows the QDOS access code:
|     OPEN (0, 1 OPEN_IN reads)  OPEN = 12 read/write, OPEN_IN = 4 read (HTTP GET),
|     OPEN_NEW / OPEN_OVER = 8 write (HTTP PUT/POST)
|
| How it works (QL Technical Guide, sections 6 and 16): this is only the access layer. Each channel
| has an input and an output queue (CH_QIN/CH_QOUT), and every serial I/O call (PRINT, INPUT,
| INKEY$, ...) is served from them by the system routine IO.SERQ. Open does not talk to FujiNet:
| it sets the channel up and marks it OPENING. The physical layer fills and empties the queues
| and does the FujiNet open and close:
|   phase 1  a helper job (fnsrv), FujiBus over ser2 - a driver may not make I/O traps itself
|   phase 2  a scheduler loop task talking to the ROM port hardware (planned)
| Close only marks the channel CLOSING: the physical layer sends what is still queued, closes the
| FujiNet connection and releases the channel block (Technical Guide 6.4.2). Until then the unit
| is in use (ERR.IU).
|
| The code is position independent (no absolute addresses): it can run from RESPR memory or a ROM.

| ---- system
        .equ MT_INF, 0x00  | TRAP #1: A0 = system variables
        .equ MT_LIOD, 0x20  | TRAP #1: link a device driver, A0 = its link ($18 in the block)
        .equ MT_LPOLL, 0x1c  | TRAP #1: link a 50/60 Hz poll task, A0 = its link ($08 in the block)
        .equ MM_ALCHP, 0xc0  | vector: allocate common heap, D1 = size -> A0 (cleared)
        .equ IO_QSET, 0xdc  | vector: set up a queue, A2 = queue, D1 = length
        .equ IO_QEOF, 0xe4  | vector: put EOF into queue A2
        .equ IO_SERQ, 0xe8  | vector: serial I/O on CH_QIN/CH_QOUT
        .equ ERR_NF, -7
        .equ ERR_IU, -9
        .equ ERR_OM, -3

| ---- the driver definition block (DD_), offsets from A3
        .equ DD_IO, 0x1c  | address of the I/O routine
        .equ DD_OPEN, 0x20
        .equ DD_CLOSE, 0x24
        .equ DD_MAGIC, 0x28  | 'FNQL': how the physical layer finds this block
        .equ DD_VERSION, 0x2c  | word
        .equ DD_SLOTS, 0x30  | 8 longs: channel block of unit 1-8, 0 = free
        .equ DD_TICKS, 0x50  | long: counts the 50/60 Hz poll interrupts (a frame clock for programs)
        .equ DD_FLAGS, 0x54  | byte: bit 0 = the ROM's scheduler task is the physical layer (no fnsrv)
        .equ DD_LEN, 0x56

| ---- the channel definition block (CH_), offsets from its base
        .equ CH_QIN, 0x18
        .equ CH_QOUT, 0x1c
        .equ CH_UNIT, 0x20  | byte 1-8
        .equ CH_STATE, 0x21  | byte, ST_ below
        .equ CH_MODE, 0x22  | byte: FujiNet open mode (aux1)
        .equ CH_NETOPEN, 0x23  | byte: set by the physical layer once FujiNet's open succeeded
        .equ CH_URLLEN, 0x24  | word
        .equ CH_URL, 0x26  | the devicespec, "N1:TCP://..." (URLMAX bytes)
        .equ URLMAX, 256
        .equ QINLEN, 2048  | bytes in the input queue: room for big NET READs
        .equ QLEN, 512  | bytes in the output queue
        .equ CH_INQ, CH_URL+URLMAX  | $126
        .equ CH_OUTQ, CH_INQ+0x10+QINLEN+2
        .equ CH_LEN, CH_OUTQ+0x10+QLEN+2

        .equ ST_OPENING, 1  | open requested, physical layer not done yet
        .equ ST_OPEN, 2
        .equ ST_EOF, 3  | the connection ended: EOF is in the input queue
        .equ ST_FAILED, 4  | FujiNet refused the open: EOF is in the input queue
        .equ ST_CLOSING, 5  | closed by QDOS, physical layer has to finish and release it

        .ifndef FNROM
        | org 0: GNU as starts the section at 0

| ---- CALL entry: link the driver (user mode, from SuperBASIC; must keep A6, return D0)
init:
        movem.l %d1-%d3/%a0-%a3,-(%a7)
        lea     ddb(%pc),%a3
        jbsr    setup
        movem.l (%a7)+,%d1-%d3/%a0-%a3
        moveq   #0,%d0
        rts
        .endif

| ---- fill in the driver definition block at A3 and link it (I/O driver + poll task).
| Smashes D0-D3/A0-A3. The ROM (ql/fnrom.s) calls it with a block from the common heap.
setup:
        lea     io(%pc),%a0
        move.l  %a0,DD_IO(%a3)
        lea     open(%pc),%a0
        move.l  %a0,DD_OPEN(%a3)
        lea     close(%pc),%a0
        move.l  %a0,DD_CLOSE(%a3)
        lea     poll(%pc),%a0
        move.l  %a0,0x0c(%a3)
        move.l  #0x464e514c,DD_MAGIC(%a3)
        move.w  #3,DD_VERSION(%a3)
        clr.l   DD_TICKS(%a3)
        clr.w   DD_FLAGS(%a3)
        lea     DD_SLOTS(%a3),%a0
        moveq   #7,%d0
setup.clr:
        clr.l   (%a0)+
        dbra    %d0,setup.clr
        lea     0x18(%a3),%a0  | the I/O driver link
        moveq   #MT_LIOD,%d0
        trap    #1
        lea     0x08(%a3),%a0  | the poll task link
        moveq   #MT_LPOLL,%d0
        trap    #1
        rts

| ---- open: A0 = name (word length + characters), D3 = access code, A3 = ddb, A6 = system variables
| Every open in the system passes through here first: a name that is not ours must leave all
| registers as they were (the IOSS goes on to the next driver with them).
open:
        move.w  (%a0),%d0  | length
        cmp.w   #4,%d0  | "n1_" and at least one character
        jlt     open.notme
        move.b  2(%a0),%d0
        or.b    #0x20,%d0
        cmp.b   #0x6e,%d0
        jne     open.notme
        move.b  4(%a0),%d0
        cmp.b   #0x5f,%d0
        jne     open.notme
        move.b  3(%a0),%d0
        sub.b   #0x31,%d0  | unit - 1
        cmp.b   #7,%d0
        jhi     open.notme
| ours from here on
        move.w  (%a0)+,%d1  | length
        moveq   #0,%d2
        move.b  %d0,%d2
        lsl.w   #2,%d2
        tst.l   DD_SLOTS(%a3,%d2.w)
        jne     open.inuse
        move.l  %a0,%a4  | name
        move.w  %d1,%d4  | its length
        move.w  %d2,%d5  | slot offset
        move.b  %d3,%d7  | access code (MM.ALCHP smashes D2/D3)
        move.l  %a3,-(%a7)
        move.l  #CH_LEN,%d1
        move.w  MM_ALCHP,%a2
        jsr     (%a2)  | -> A0 = channel block (cleared)
        move.l  (%a7)+,%a3
        tst.l   %d0
        jne     open.done

| the queues
        move.l  %a3,-(%a7)
        lea     CH_INQ(%a0),%a2
        move.l  %a2,CH_QIN(%a0)
        move.l  #QINLEN,%d1
        move.w  IO_QSET,%a1
        jsr     (%a1)
        lea     CH_OUTQ(%a0),%a2
        move.l  %a2,CH_QOUT(%a0)
        move.l  #QLEN,%d1
        move.w  IO_QSET,%a1
        jsr     (%a1)
        move.l  (%a7)+,%a3

| unit, mode
        move.w  %d5,%d0
        lsr.w   #2,%d0
        addq.b  #1,%d0
        move.b  %d0,CH_UNIT(%a0)
        moveq   #12,%d0  | OPEN: read/write
        cmp.b   #1,%d7
        jne     open.notin
        moveq   #4,%d0  | OPEN_IN: read
open.notin:
        cmp.b   #2,%d7
        jcs     open.mode
        moveq   #8,%d0  | OPEN_NEW, OPEN_OVER: write
open.mode:
        move.b  %d0,CH_MODE(%a0)

| the devicespec: "N" unit ":" then the rest of the name, scheme upper case up to ':'
        lea     CH_URL(%a0),%a1
        move.b  #0x4e,(%a1)+
        move.b  CH_UNIT(%a0),%d0
        add.b   #0x30,%d0
        move.b  %d0,(%a1)+
        move.b  #0x3a,(%a1)+
        lea     3(%a4),%a2  | after "n1_"
        subq.w  #3,%d4
        cmp.w   #URLMAX-4,%d4
        jls     open.lenok
        move.w  #URLMAX-4,%d4
open.lenok:
        move.w  %d4,%d1
        addq.w  #3,%d1
        move.w  %d1,CH_URLLEN(%a0)
        moveq   #1,%d6  | 1 = still in the scheme
        jra     open.copyin
open.copy:
        move.b  (%a2)+,%d0
        tst.b   %d6
        jeq     open.put
        cmp.b   #0x3a,%d0
        jne     open.upper
        moveq   #0,%d6
        jra     open.put
open.upper:
        cmp.b   #0x61,%d0
        jcs     open.put
        cmp.b   #0x7a,%d0
        jhi     open.put
        sub.b   #0x20,%d0
open.put:
        move.b  %d0,(%a1)+
open.copyin:
        dbra    %d4,open.copy
        clr.b   (%a1)  | FujiNet wants a 0 at the end

        move.b  #ST_OPENING,CH_STATE(%a0)
        move.l  %a0,DD_SLOTS(%a3,%d5.w)
        moveq   #0,%d0
open.done:
        rts
open.notme:
        moveq   #ERR_NF,%d0
        rts
open.inuse:
        moveq   #ERR_IU,%d0
        rts

| ---- close: A0 = channel block. The physical layer finishes it (see the top).
close:
        move.b  #ST_CLOSING,CH_STATE(%a0)
        moveq   #0,%d0
        rts

| ---- poll task, every frame (A3 = ddb): the frame clock
poll:
        addq.l  #1,DD_TICKS(%a3)
        rts

| ---- I/O: standard IOSS registers, A0 = channel block
io:
        cmp.b   #ST_FAILED,CH_STATE(%a0)
        jeq     io.failed
        move.w  IO_SERQ,%a4
        jmp     (%a4)
io.failed:
        moveq   #ERR_NF,%d0  | FujiNet refused the open: "not found"
        rts

        .ifndef FNROM
        .balign 4
ddb:
        .space DD_LEN  | the driver definition block (inside the RESPR area)
        .endif

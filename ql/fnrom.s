| fnrom.s - the ROM of the FujiNet ROM-port board (docs/romport.md). objcopy -O binary, position
| independent.
| GNU as syntax (m68k-linux-gnu-as, apt: binutils-m68k-linux-gnu): registers %d0/%a0, | comments,
| 0x hex, local labels as <routine>.<name>. Translated from vasm's Motorola syntax on 2026-12-23 by
| tools/vasm2gas.py; the binary is the same as vasm's except equivalent CMPI/CMP-style encodings
| (tools/equivcheck.py).
|
| At boot QDOS finds the header at $0C000 and calls the init routine below. It links
|   - the access layer: the n1_-n8_ driver (ql/fndrv.s, included), and
|   - the physical layer: a scheduler loop task (below) that does what the job ql/fnsrv.c does in
|     phase 1 - FujiNet open/close, the queues to and from NET WRITE/STATUS/READ - through the
|     board's registers instead of ser2.
| Both share one block in the common heap (a ROM cannot hold data): fndrv's definition block, then the
| task's state and packet buffer (E_ below). On a pure QL the boot scan may meet this ROM a second
| time through the A18/A19 mirror at $CC000 (romport.md, section 5): init does nothing if an 'FNQL'
| block is in the driver list already.
|
| The task (QL Technical Guide 6.3.3): called from the scheduler loop in supervisor mode, ~50 times a
| second while jobs are busy, more often when idle; A3 = the block, A6 = system variables, at most 64
| bytes of stack, all registers free. It never waits for long: one FujiBus transaction at a time; a
| pass sends up to MAXT requests and polls SPIN times for each reply; a reply that has not come by then
| is collected on later passes (E_STATE), and dropped after TIMEOUT frames.
|
|
| SuperBASIC keywords (QDOS links them from the header before init; at the end of this file):
|   FN_INFO [#ch]          the ROM, the board, the link, and every unit in use with its state and URL
|   FN_GET url$ [,file$] [,seconds]  download: url$ to the file, or to #1 without one.
|                          "http://..." takes the first free unit, "n3_http://..." that unit. Gives up
|                          with "not complete" when nothing came for seconds (default 30, 0 = never)
|   FN_LINK                function: 1 if the board has a link to FujiNet, else 0
|
| Port registers (romport.md, section 2), always through A5 = $FE00: an absolute short $FF01 would
| sign-extend to $FFFF01, and a real QL decodes 20 address lines. Registers $FE00-$FFFF belong to the
| board: the image must stay below $FE00 (15.5K).

        .equ FNROM, 1
        .equ MT_ALCHP, 0x18  | TRAP #1: allocate common heap, D1 = length, D2 = owner -> A0
        .equ MT_LSCHD, 0x1e  | TRAP #1: link a scheduler loop task, A0 = its link ($10 in the block)
        .equ SV_DRLST, 0x44  | system variables: the device driver list
        .equ IO_QTEST, 0xde  | vectors (QL Technical Guide, IO.QSET): A2 = queue; keep D2/D3/A0-A2,
        .equ IO_QIN, 0xe0  |   change A3
        .equ IO_QOUT, 0xe2
        .equ IO_QEOFV, 0xe4
        .equ MM_RECHP, 0xc2  | release common heap, A0 = block

        .equ PORT, 0xfe00  | the board's registers, relative to A5:
        .equ R_RX, 0x100  |   $FF00 the next byte from FujiNet
        .equ R_STATUS, 0x101  |   $FF01 bit 0 RXA, bit 1 TXF
        .equ R_RESET, 0x10f  |   $FF0F both FIFOs cleared

        .equ SLIP_END, 0xc0
        .equ SLIP_ESC, 0xdb
        .equ PKTMAX, 600
        .equ DATAMAX, 512
        .equ MAXT, 4  | transactions a pass
        .equ SPIN, 1500  | status polls for a reply within a pass (~5 ms)
        .equ QROOM, QINLEN-16  | room in an empty input queue (IO.QTEST says nothing then)
        .equ TIMEOUT, 500  | frames until a reply is given up (10 s, as fujibus.c)

| the task's state, after fndrv's block (DD_LEN)
        .equ E_STATE, DD_LEN+0  | byte: 0 idle, else a reply is awaited
        .equ E_INF, DD_LEN+1  | byte: inside a SLIP frame
        .equ E_ESC, DD_LEN+2  | byte: after SLIP_ESC
        .equ E_CMD, DD_LEN+3  | byte: the command of the transaction
        .equ E_SLOT, DD_LEN+4  | word: its slot (offset in DD_SLOTS)
        .equ E_RXN, DD_LEN+6  | word: reply bytes collected
        .equ E_T0, DD_LEN+8  | long: DD_TICKS when it was sent
        .equ E_RR, DD_LEN+12  | word: the slot to look at first next time
        .equ E_WAIT, DD_LEN+14  | 8 words: bytes FujiNet said it holds for the unit
        .equ E_POLLT, DD_LEN+30  | 8 longs: no STATUS for the unit before this tick
        .equ E_DEV, DD_LEN+62  | byte: the device of the transaction
        .equ E_PKT, DD_LEN+64  | the packet: request, then reply
        .equ E_END, E_PKT+PKTMAX

        | org 0: GNU as starts the section at 0
base:
        .long 0x4afb0001
        .word procs-base  | SuperBASIC keywords (the end of this file)
        .word rominit-base
        .word namend-name
name:
        .ascii "FujiNet ROM port v2"
        .byte 10
namend:
        .even

| init: user mode, A3 = ROM base, must keep A6 and restore A0/A3, at most 128 bytes of stack
rominit:
        movem.l %d0-%d3/%a0-%a3,-(%a7)
        moveq   #MT_INF,%d0
        trap    #1  | A0 = system variables
        move.l  SV_DRLST(%a0),%a1
rominit.find:
        move.l  %a1,%d0
        jeq     rominit.new
        cmp.l   #0x464e514c,0x10(%a1)  | DD_MAGIC ($28) seen from the link ($18)
        jeq     rominit.done  | linked already (the mirror, or an LBYTES'd fndrv)
        move.l  (%a1),%a1
        jra     rominit.find
rominit.new:
        moveq   #MT_ALCHP,%d0
        move.l  #E_END,%d1
        moveq   #0,%d2  | owner: job 0, never removed
        trap    #1
        tst.l   %d0
        jne     rominit.done
        move.l  %a0,%a3
        lea     DD_LEN(%a3),%a1  | the task's state starts empty
        move.w  #(E_PKT-DD_LEN)/2-1,%d0
rominit.clr:
        clr.w   (%a1)+
        dbra    %d0,rominit.clr
        move.l  %a3,-(%a7)
        jbsr    setup  | fndrv: fill in, link the driver and the poll task
        move.l  (%a7)+,%a3
        bset    #0,DD_FLAGS(%a3)  | the physical layer is here: fnsrv must not start
        lea     sched(%pc),%a1
        move.l  %a1,0x14(%a3)
        lea     0x10(%a3),%a0  | the scheduler loop link
        moveq   #MT_LSCHD,%d0
        trap    #1
        move.l  #PORT,%a1
        move.b  R_RESET(%a1),%d0  | both FIFOs empty: start in step
rominit.done:
        movem.l (%a7)+,%d0-%d3/%a0-%a3
        rts

        .equ FB_NET, 0x71  | FujiNet's N1: (N2-N8 follow)
        .equ FB_ACK, 0x06

        .include "fndrv.s"

| =====================================================================================================
| The physical layer: the scheduler loop task. Registers inside:
|   A4 = the block (fndrv's DD_ + the task's E_), A5 = PORT, A6 = system variables,
|   A0 = the channel block, D7 = its slot (0, 4, .. 28), D5/D6 = the pass's counters.
| Subroutines use D0-D4, A1-A2 (the queue vectors keep D2/D3/A0-A2, change A3).

sched:
        move.l  %a3,%a4
        move.l  #PORT,%a5
        tst.b   E_STATE(%a4)
        jeq     sched.work
        jbsr    collect  | a reply from an earlier pass?
        tst.b   %d0
        jne     sched.got
        move.l  DD_TICKS(%a4),%d0
        sub.l   E_T0(%a4),%d0
        cmp.l   #TIMEOUT,%d0
        jcs     sched.ret  | still waiting
        jbsr    timeout
        jra     sched.work
sched.got:
        jbsr    reply
sched.work:
        moveq   #MAXT-1,%d6
sched.next:
        jbsr    pick  | sends a request if there is work
        tst.b   %d0
        jeq     sched.ret
        move.w  #SPIN-1,%d5
sched.spin:
        jbsr    collect
        tst.b   %d0
        jne     sched.done
        dbra    %d5,sched.spin
        rts  | the reply comes later: E_STATE stays set
sched.done:
        jbsr    reply
        dbra    %d6,sched.next
sched.ret:
        rts

| ---- the channel and its state

chan:
        move.w  E_SLOT(%a4),%d7  | A0 = the transaction's channel block (Z set: none)
        move.l  DD_SLOTS(%a4,%d7.w),%d0
        move.l  %d0,%a0
        rts

waitp:
        move.w  %d7,%d1  | A1 = &E_WAIT[slot]. Uses D1 only: callers keep D0 and D2
        lsr.w   #1,%d1
        lea     E_WAIT(%a4,%d1.w),%a1
        rts

pollin:
        move.l  DD_TICKS(%a4),%d0  | no STATUS for this unit before D1 frames from now
        add.l   %d1,%d0
        move.l  %d0,E_POLLT(%a4,%d7.w)
        rts

qeof:
        move.l  CH_QIN(%a0),%a2  | end of file into the channel's input queue
        move.w  IO_QEOFV,%a1
        jmp     (%a1)

release:
        clr.l   DD_SLOTS(%a4,%d7.w)  | the unit is free; the channel block goes back to the heap
        jbsr    waitp
        clr.w   (%a1)
        move.w  MM_RECHP,%a1
        jmp     (%a1)

| ---- pick the next work, round robin from E_RR; D0 = 1 when a request went out

pick:
        moveq   #7,%d4
        move.w  E_RR(%a4),%d7
pick.slot:
        move.l  DD_SLOTS(%a4,%d7.w),%d0
        jeq     pick.skip
        move.l  %d0,%a0
        move.b  CH_STATE(%a0),%d0
        cmp.b   #ST_OPENING,%d0
        jeq     do_open
        cmp.b   #ST_OPEN,%d0
        jeq     pick.open
        cmp.b   #ST_CLOSING,%d0
        jeq     pick.closing
pick.skip:
        addq.w  #4,%d7
        and.w   #31,%d7
        dbra    %d4,pick.slot
        moveq   #0,%d0
        rts
pick.open:
        move.l  CH_QOUT(%a0),%a2  | something to send?
        move.w  IO_QTEST,%a1
        jsr     (%a1)
        tst.l   %d0
        jeq     do_write
        jbsr    waitp  | FujiNet holds bytes for us, and the input queue has room?
        tst.w   (%a1)
        jeq     pick.poll
        move.l  CH_QIN(%a0),%a2
        move.w  IO_QTEST,%a1
        jsr     (%a1)  | D2 = free space - but only if the queue holds bytes:
        tst.l   %d0  |   empty (ERR.NC) leaves D2 as it was
        jeq     pick.room
        move.w  #QROOM,%d2
pick.room:
        tst.w   %d2
        jne     do_read
        jra     pick.skip
pick.poll:
        move.l  DD_TICKS(%a4),%d0
        cmp.l   E_POLLT(%a4,%d7.w),%d0
        jcs     pick.skip
        jra     do_status
pick.closing:
        tst.b   CH_NETOPEN(%a0)
        jeq     pick.gone
        move.l  CH_QOUT(%a0),%a2  | send what is left, then NET CLOSE
        move.w  IO_QTEST,%a1
        jsr     (%a1)
        tst.l   %d0
        jeq     do_write
        jra     do_close
pick.gone:
        jbsr    release  | never opened at FujiNet: just free it
        jra     pick.skip

| ---- the requests: pkt[0..5] header, then parameters and payload; D3 = the length so far

begin:
        move.w  %d7,E_SLOT(%a4)  | D0 = command, D1 = first descriptor
        move.b  %d0,E_CMD(%a4)
        lea     E_PKT(%a4),%a1
        move.b  CH_UNIT(%a0),%d2
        add.b   #FB_NET-1,%d2
        move.b  %d2,E_DEV(%a4)
        move.b  %d2,(%a1)
        move.b  %d0,1(%a1)
        move.b  %d1,5(%a1)
        moveq   #6,%d3
        rts

do_open:
        moveq   #0x4f,%d0
        moveq   #2,%d1  | two 1-byte parameters
        jbsr    begin
        move.b  CH_MODE(%a0),6(%a1)
        clr.b   7(%a1)  | no translation
        move.w  CH_URLLEN(%a0),%d0  | the devicespec and its 0
        lea     CH_URL(%a0),%a2
        addq.l  #8,%a1
        moveq   #8,%d3
do_open.copy:
        move.b  (%a2)+,(%a1)+
        addq.w  #1,%d3
        dbra    %d0,do_open.copy
        jra     go

do_write:
        moveq   #0x57,%d0
        moveq   #5,%d1  | one 2-byte parameter
        jbsr    begin
        moveq   #8,%d3
        move.w  #DATAMAX-1,%d4
do_write.take:
        move.l  CH_QOUT(%a0),%a2
        move.w  IO_QOUT,%a1
        jsr     (%a1)  | D1 = the byte
        tst.l   %d0
        jne     do_write.taken
        lea     E_PKT(%a4),%a1
        move.b  %d1,0(%a1,%d3.w)
        addq.w  #1,%d3
        dbra    %d4,do_write.take
do_write.taken:
        lea     E_PKT(%a4),%a1
        move.w  %d3,%d0
        subq.w  #8,%d0
        move.b  %d0,6(%a1)
        lsr.w   #8,%d0
        move.b  %d0,7(%a1)
        jra     go

do_status:
        moveq   #0x53,%d0
        moveq   #0,%d1
        jbsr    begin
        jra     go

do_read:
        jbsr    waitp  | min(waiting at FujiNet, room here, DATAMAX); D2 = room
        move.w  (%a1),%d4
        cmp.w   %d2,%d4
        jls     do_read.r1
        move.w  %d2,%d4
do_read.r1:
        cmp.w   #DATAMAX,%d4
        jls     do_read.r2
        move.w  #DATAMAX,%d4
do_read.r2:
        moveq   #0x52,%d0
        moveq   #5,%d1
        jbsr    begin
        move.b  %d4,6(%a1)
        lsr.w   #8,%d4
        move.b  %d4,7(%a1)
        moveq   #8,%d3
        jra     go

do_close:
        moveq   #0x43,%d0
        moveq   #0,%d1
        jbsr    begin
| fall into go

| ---- go: length, checksum, SLIP out through the port; then wait for the reply
go:
        lea     E_PKT(%a4),%a1
        move.b  %d3,2(%a1)
        move.w  %d3,%d0
        lsr.w   #8,%d0
        move.b  %d0,3(%a1)
        clr.b   4(%a1)
        jbsr    csum
        move.b  %d0,4(%a1)
        move.b  R_RESET(%a5),%d0  | nothing stale in the FIFOs
        clr.b   E_INF(%a4)
        clr.b   E_ESC(%a4)
        clr.w   E_RXN(%a4)
        move.w  #SLIP_END,%d1
        jbsr    put
        lea     E_PKT(%a4),%a2
        move.w  %d3,%d4
        subq.w  #1,%d4
go.byte:
        move.b  (%a2)+,%d1
        cmp.b   #SLIP_END,%d1
        jne     go.notend
        move.w  #SLIP_ESC,%d1
        jbsr    put
        move.b  #0xdc,%d1
        jra     go.put
go.notend:
        cmp.b   #SLIP_ESC,%d1
        jne     go.put
        jbsr    put
        move.b  #0xdd,%d1
go.put:
        jbsr    put
        dbra    %d4,go.byte
        move.w  #SLIP_END,%d1
        jbsr    put
        move.l  DD_TICKS(%a4),E_T0(%a4)
        st      E_STATE(%a4)
        addq.w  #4,%d7  | the next pick starts after this unit
        and.w   #31,%d7
        move.w  %d7,E_RR(%a4)
        moveq   #1,%d0
        rts

put:
        btst    #1,R_STATUS(%a5)  | TX FIFO full: wait (the board empties it at USB speed)
        jne     put
        and.w   #0xff,%d1
        move.b  0(%a5,%d1.w),%d0  | the read of $FE00+b sends b
        rts

| the 8-bit sum with the carry folded back in, over D3 bytes of E_PKT -> D0. Uses D1, D2, A2 only
| (keeps A1, D3, D4): (s >> 8) + (s & $FF) is s - $FF once s passes $FF.
csum:
        moveq   #0,%d0
        moveq   #0,%d1
        lea     E_PKT(%a4),%a2
        move.w  %d3,%d2
        subq.w  #1,%d2
csum.add:
        move.b  (%a2)+,%d1
        add.w   %d1,%d0
        cmp.w   #0xff,%d0
        jls     csum.ok
        sub.w   #0xff,%d0
csum.ok:
        dbra    %d2,csum.add
        rts

| ---- collect: reply bytes from the port, SLIP-decoded into E_PKT. D0 = 1 when a frame is complete
collect:
        btst    #0,R_STATUS(%a5)
        jeq     collect.none
        moveq   #0,%d1
        move.b  R_RX(%a5),%d1
        tst.b   E_INF(%a4)
        jne     collect.in
        cmp.b   #SLIP_END,%d1  | before the frame: wait for its start
        jne     collect
        st      E_INF(%a4)
        clr.w   E_RXN(%a4)
        clr.b   E_ESC(%a4)
        jra     collect
collect.in:
        cmp.b   #SLIP_END,%d1
        jne     collect.data
        tst.w   E_RXN(%a4)
        jeq     collect  | an empty frame
        clr.b   E_INF(%a4)
        moveq   #1,%d0
        rts
collect.data:
        tst.b   E_ESC(%a4)
        jeq     collect.plain
        clr.b   E_ESC(%a4)
        cmp.b   #0xdc,%d1
        jne     collect.esc
        move.b  #SLIP_END,%d1
        jra     collect.store
collect.esc:
        move.b  #SLIP_ESC,%d1
        jra     collect.store
collect.plain:
        cmp.b   #SLIP_ESC,%d1
        jne     collect.store
        st      E_ESC(%a4)
        jra     collect
collect.store:
        move.w  E_RXN(%a4),%d2
        cmp.w   #PKTMAX,%d2
        jcc     collect
        lea     E_PKT(%a4),%a2
        move.b  %d1,0(%a2,%d2.w)
        addq.w  #1,E_RXN(%a4)
        jra     collect
collect.none:
        moveq   #0,%d0
        rts

| ---- timeout: no reply. Start in step again; an open that got no answer has failed.
timeout:
        clr.b   E_STATE(%a4)
        move.b  R_RESET(%a5),%d0
        jbsr    chan
        jeq     timeout.t9
        jbsr    waitp
        clr.w   (%a1)
        cmp.b   #0x4f,E_CMD(%a4)
        jne     timeout.t1
        move.b  #ST_FAILED,CH_STATE(%a0)
        jra     qeof
timeout.t1:
        cmp.b   #0x43,E_CMD(%a4)
        jeq     release
timeout.t9:
        rts

| ---- reply: check the frame (length, device, checksum), find the payload, act on it
reply:
        clr.b   E_STATE(%a4)
        move.w  E_RXN(%a4),%d3
        lea     E_PKT(%a4),%a1
        moveq   #0,%d4  | D4.b = 1: ACK
        cmp.w   #6,%d3
        jcs     reply.act
        moveq   #0,%d0
        move.b  3(%a1),%d0
        lsl.w   #8,%d0
        move.b  2(%a1),%d0
        cmp.w   %d3,%d0
        jne     reply.act
        move.b  E_DEV(%a4),%d0
        cmp.b   (%a1),%d0
        jne     reply.act
        move.b  4(%a1),-(%a7)
        clr.b   4(%a1)
        jbsr    csum
        cmp.b   (%a7)+,%d0
        jne     reply.act
        cmp.b   #FB_ACK,1(%a1)
        jne     reply.act
        moveq   #1,%d4
| the payload: after the descriptors and the parameter bytes they announce
        lea     ptab(%pc),%a2
        moveq   #6,%d2  | D2 = position
        moveq   #0,%d1
        move.b  5(%a1),%d0
        moveq   #0,%d1
reply.desc:
        moveq   #7,%d3
        and.b   %d0,%d3
        add.b   0(%a2,%d3.w),%d1
        btst    #7,%d0
        jeq     reply.descd
        move.b  0(%a1,%d2.w),%d0
        addq.w  #1,%d2
        jra     reply.desc
reply.descd:
        add.w   %d1,%d2
        move.w  E_RXN(%a4),%d3
        sub.w   %d2,%d3  | D3 = payload bytes
        jpl     reply.act
        moveq   #0,%d4  | announced more than came: bad
reply.act:
        jbsr    chan
        jeq     reply.r9
        move.b  E_CMD(%a4),%d0
        cmp.b   #0x4f,%d0
        jeq     reply.open
        cmp.b   #0x53,%d0
        jeq     reply.status
        cmp.b   #0x52,%d0
        jeq     reply.read
        cmp.b   #0x43,%d0
        jeq     release
reply.r9:
        rts  | WRITE: nothing to do
reply.open:
        tst.b   %d4
        jeq     reply.fail
        move.b  #1,CH_NETOPEN(%a0)  | 1 = open, 2 = data came
        move.b  #ST_OPEN,CH_STATE(%a0)
        clr.l   E_POLLT(%a4,%d7.w)
        rts
reply.fail:
        move.b  #ST_FAILED,CH_STATE(%a0)
        jra     qeof
reply.status:
        moveq   #10,%d1  | NAK or broken: ask again in 10 frames
        tst.b   %d4
        jeq     pollin
        cmp.w   #4,%d3
        jcs     pollin
        lea     E_PKT(%a4),%a2
        add.w   %d2,%a2  | payload: waiting (16 bit LE), connected, error
        cmp.b   #1,CH_NETOPEN(%a0)  | an error before any data (HTTP 404: 170, TCP refused: 200)
        jne     reply.sok  |   means the open failed; EOF (136) is no error
        move.b  3(%a2),%d0
        cmp.b   #0x80,%d0
        jcs     reply.sok
        cmp.b   #136,%d0
        jeq     reply.sok
        jbsr    waitp
        clr.w   (%a1)
        jra     reply.fail
reply.sok:
        moveq   #0,%d0
        move.b  1(%a2),%d0
        lsl.w   #8,%d0
        move.b  (%a2),%d0
        jbsr    waitp
        move.w  %d0,(%a1)
        jne     reply.s9
        moveq   #1,%d1  | nothing waits: ask again next frame
        tst.b   2(%a2)
        jne     pollin
        cmp.b   #ST_OPEN,CH_STATE(%a0)
        jne     reply.s9  | closing anyway
        move.b  #ST_EOF,CH_STATE(%a0)
        jra     qeof  | connection gone and nothing left: end of file
reply.s9:
        rts
reply.read:
        jbsr    waitp
        tst.b   %d4
        jeq     reply.rnak
        move.w  (%a1),%d0  | FujiNet holds that many less
        sub.w   %d3,%d0
        jcc     reply.rw
        moveq   #0,%d0
reply.rw:
        move.w  %d0,(%a1)
        clr.l   E_POLLT(%a4,%d7.w)  | more may be there: ask at once
        subq.w  #1,%d3
        jmi     reply.r9
        move.b  #2,CH_NETOPEN(%a0)
        move.l  %a5,-(%a7)  | A5 (the port) points into the payload for a while
        lea     E_PKT(%a4),%a5
        add.w   %d2,%a5
reply.give:
        moveq   #0,%d1
        move.b  (%a5)+,%d1
        move.l  CH_QIN(%a0),%a2
        move.w  IO_QIN,%a1
        jsr     (%a1)
        dbra    %d3,reply.give
        move.l  (%a7)+,%a5
        rts
reply.rnak:
        clr.w   (%a1)
        moveq   #10,%d1
        jra     pollin

ptab:
        .byte 0, 1, 2, 3, 4, 2, 4, 4  | parameter bytes per descriptor (FujiBusPacket)
        .even

| =====================================================================================================
| SuperBASIC keywords (QL Technical Guide 9.7-9.11, 16.0). Called by the interpreter in user mode:
| A6 = the SuperBASIC area (everything in it is A6-relative and may move during a trap), A3/A5 = the
| parameters' name table entries, D0 = the error code back. Text and data go through a buffer in the
| common heap, so traps never see an address inside the SuperBASIC area.

        .equ BV_CHBAS, 0x30  | SuperBASIC variables (A6-relative): the channel table
        .equ BV_CHP, 0x34  |   its end
        .equ BV_RIP, 0x58  |   the arithmetic stack
        .equ CH_LENCH, 0x28  | one channel table entry
        .equ CA_GTINT, 0x112  | vectors: parameters to the arithmetic stack
        .equ CA_GTSTR, 0x116
        .equ BV_CHRIX, 0x11a  |   room on the arithmetic stack
        .equ UT_MTEXT, 0xd0  |   text (A1: word length + bytes) to channel A0
        .equ MT_RECHP, 0x19
        .equ IO_OPEN, 0x01  | TRAP #2
        .equ IO_CLOSE, 0x02
        .equ IO_FSTRG, 0x03  | TRAP #3
        .equ IO_SSTRG, 0x07
        .equ ERR_NC, -1
        .equ ERR_NO, -6
        .equ ERR_EF, -10
        .equ ERR_BP, -15
        .equ R_VERSION, 0x106  | $FF06 the board's interface version

procs:
        .word 2
        .word fn_info-.
        .byte 7
        .ascii "FN_INFO"
        .even
        .word fn_get-.
        .byte 6
        .ascii "FN_GET"
        .even
        .word 0
        .word 1
        .word fn_link-.
        .byte 7
        .ascii "FN_LINK"
        .even
        .word 0

| ---- helpers

| D1 = a SuperBASIC channel number -> A0 = its channel ID. D0 = 0 or ERR.NO
basch:
        and.l   #0xffff,%d1
        mulu    #CH_LENCH,%d1
        add.l   BV_CHBAS(%a6),%d1
        cmp.l   BV_CHP(%a6),%d1
        jcc     basch.no
        move.l  0(%a6,%d1.l),%a0
        move.l  %a0,%d0
        jmi     basch.no  | closed
        moveq   #0,%d0
        rts
basch.no:
        moveq   #ERR_NO,%d0
        rts

| -> A4 = the driver block (via the 'FNQL' magic in the driver list). D0 = 0 or ERR.NF
findblk:
        moveq   #MT_INF,%d0
        trap    #1
        move.l  SV_DRLST(%a0),%a4
findblk.f:
        move.l  %a4,%d0
        jeq     findblk.none
        cmp.l   #0x464e514c,0x10(%a4)
        jeq     findblk.got
        move.l  (%a4),%a4
        jra     findblk.f
findblk.got:
        lea     -0x18(%a4),%a4
        moveq   #0,%d0
        rts
findblk.none:
        moveq   #ERR_NF,%d0
        rts

| D1 = bytes -> A0 = a buffer in the common heap, owned by the calling job. D0 = error
alloc:
        moveq   #MT_ALCHP,%d0
        moveq   #-1,%d2
        trap    #1
        tst.l   %d0
        rts

free:
        moveq   #MT_RECHP,%d0  | A0 = the buffer
        trap    #1
        rts

| append the 0-terminated text at A1 at A2
cat:
        move.b  (%a1)+,(%a2)+
        jne     cat
        subq.l  #1,%a2
        rts

| append D0.l in decimal at A2. Uses D0-D3
decimal:
        moveq   #0,%d3  | digits on the stack
decimal.div:
        moveq   #0,%d1  | D0 / 10 in two steps (DIVU gives 16-bit quotients)
        move.w  %d0,%d1
        clr.w   %d0
        swap    %d0
        divu    #10,%d0  | remainder:quotient of the high word
        move.w  %d0,%d2
        move.w  %d1,%d0
        divu    #10,%d0  | remainder:quotient of (remainder, low word)
        move.l  %d0,%d1
        swap    %d1  | D1.w = the digit
        swap    %d2
        move.w  %d0,%d2
        move.l  %d2,%d0  | the quotient
        add.b   #0x30,%d1
        move.w  %d1,-(%a7)
        addq.w  #1,%d3
        tst.l   %d0
        jne     decimal.div
        subq.w  #1,%d3
decimal.out:
        move.w  (%a7)+,%d1
        move.b  %d1,(%a2)+
        dbra    %d3,decimal.out
        rts

| send the text built at D6+2 .. A2 to channel A5: the length goes in front
send:
        move.l  %d6,%a1
        move.l  %a2,%d0
        sub.l   %a1,%d0
        subq.w  #2,%d0
        move.w  %d0,(%a1)
        move.l  %a5,%a0
        move.w  UT_MTEXT,%a2
        jmp     (%a2)

| ---- FN_LINK: 1 if the board has a link to FujiNet
fn_link:
        moveq   #ERR_BP,%d0
        cmp.l   %a3,%a5
        jne     fn_link.ret  | no parameters
        moveq   #0,%d4
        move.l  #PORT,%a0
        btst    #6,R_STATUS(%a0)
        jeq     fn_link.val
        moveq   #1,%d4
fn_link.val:
        moveq   #2,%d1  | an integer on the arithmetic stack
        move.w  BV_CHRIX,%a2
        jsr     (%a2)
        move.l  BV_RIP(%a6),%a1
        subq.l  #2,%a1
        move.w  %d4,0(%a6,%a1.l)
        move.l  %a1,BV_RIP(%a6)
        moveq   #3,%d4  | integer
        moveq   #0,%d0
fn_link.ret:
        rts

| ---- FN_INFO [#ch]: D6 = the line buffer, A4 = the block, A5 = the channel, D7 = the slot, D5 = units
        .equ LBUF, 2+16+URLMAX+2

fn_info:
        movem.l %d4-%d7/%a4-%a5,-(%a7)
        moveq   #1,%d1  | #1 unless a channel is given
        cmp.l   %a3,%a5
        jeq     fn_info.ch
        move.w  CA_GTINT,%a2
        jsr     (%a2)
        jne     fn_info.exit
        moveq   #ERR_BP,%d0
        cmp.w   #1,%d3
        jne     fn_info.exit
        move.w  0(%a6,%a1.l),%d1
fn_info.ch:
        jbsr    basch
        jne     fn_info.exit
        move.l  %a0,%a5
        jbsr    findblk
        jne     fn_info.exit
        move.l  #LBUF,%d1
        jbsr    alloc
        jne     fn_info.exit
        move.l  %a0,%d6
        lea     2(%a0),%a2  | "FujiNet ROM port v2, board v1, link up"
        lea     name(%pc),%a1
        moveq   #namend-name-2,%d0
fn_info.nm:
        move.b  (%a1)+,(%a2)+
        dbra    %d0,fn_info.nm
        lea     t_board(%pc),%a1
        jbsr    cat
        move.l  #PORT,%a0
        moveq   #0,%d0
        move.b  R_VERSION(%a0),%d0
        jbsr    decimal
        lea     t_up(%pc),%a1
        move.l  #PORT,%a0
        btst    #6,R_STATUS(%a0)
        jne     fn_info.link
        lea     t_down(%pc),%a1
fn_info.link:
        jbsr    cat
        jbsr    send
        moveq   #0,%d5
        moveq   #0,%d7
fn_info.unit:
        move.l  %d6,%a2  | "N1: open     TCP://127.0.0.1:6801/"
        addq.l  #2,%a2
        trap    #0  | supervisor mode: the task cannot release the channel now
        move.l  DD_SLOTS(%a4,%d7.w),%d0
        jeq     fn_info.free
        move.l  %d0,%a0
        move.b  #0x4e,(%a2)+
        move.b  CH_UNIT(%a0),%d0
        add.b   #0x30,%d0
        move.b  %d0,(%a2)+
        move.b  #0x3a,(%a2)+
        move.b  #0x20,(%a2)+
        moveq   #0,%d0
        move.b  CH_STATE(%a0),%d0
        cmp.b   #ST_CLOSING,%d0
        jls     fn_info.st
        moveq   #0,%d0
fn_info.st:
        lsl.w   #3,%d0
        lea     t_state(%pc),%a1
        add.w   %d0,%a1
        moveq   #7,%d0
fn_info.sc:
        move.b  (%a1)+,(%a2)+
        dbra    %d0,fn_info.sc
        lea     CH_URL+3(%a0),%a1  | the URL after "N1:"
        move.w  CH_URLLEN(%a0),%d0
        subq.w  #4,%d0
        jmi     fn_info.lf
fn_info.uc:
        move.b  (%a1)+,(%a2)+
        dbra    %d0,fn_info.uc
fn_info.lf:
        move.b  #10,(%a2)+
        and.w   #0xdfff,%sr  | user mode again
        addq.w  #1,%d5
        jbsr    send
        jra     fn_info.next
fn_info.free:
        and.w   #0xdfff,%sr
fn_info.next:
        addq.w  #4,%d7
        cmp.w   #32,%d7
        jcs     fn_info.unit
        tst.w   %d5
        jne     fn_info.done
        move.l  %d6,%a2
        addq.l  #2,%a2
        lea     t_none(%pc),%a1
        jbsr    cat
        jbsr    send
fn_info.done:
        move.l  %d6,%a0
        jbsr    free
        moveq   #0,%d0
fn_info.exit:
        movem.l (%a7)+,%d4-%d7/%a4-%a5
        tst.l   %d0
        rts

t_board:
        .ascii ", board v"
        .byte 0
t_up:
        .ascii ", link up"
        .byte 10, 0
t_down:
        .ascii ", link down"
        .byte 10, 0
t_none:
        .ascii "no units in use"
        .byte 10, 0
t_state:
        .ascii "?       opening open    eof     failed  closing "
        .even

|---- FN_GET url$ [,file$] [,seconds]: the buffer (A4) holds the names, the data and the settings.
| D5 = 1: to a file, D6 = the destination, A5 = the source, D7 = bytes copied. seconds: give up when
| nothing came for that long (default GETIDLE, 0 = wait for ever); the rest stays in the file.
        .equ G_NAME, 0  | word length, "n1_" + the URL
        .equ G_FILE, G_NAME+4+URLMAX
        .equ G_DATA, G_FILE+2+URLMAX
        .equ G_TIME, G_DATA+DATAMAX  | word: the idle timeout in frames, -1 = none
        .equ G_AUTO, G_TIME+2  | word: 1 = the unit is ours to choose
        .equ G_ENDP, G_AUTO+2  | long: A5 of the call (the last parameter)
        .equ G_LEN, G_ENDP+4
        .equ GETIDLE, 30  | seconds
        .equ GETMAX, 600  | seconds: the most a word of frames holds

fn_get:
        movem.l %d4-%d7/%a4-%a5,-(%a7)
        move.l  #G_LEN,%d1  | the buffer first: CA.GTSTR's strings are only good until a trap
        jbsr    alloc
        jne     fn_get.exit
        move.l  %a0,%a4
        move.l  %a5,G_ENDP(%a4)  | the CA. routines smash D4/D6: the state lives in the buffer
        move.w  #GETIDLE*50,G_TIME(%a4)
        moveq   #0,%d5
        moveq   #ERR_BP,%d0
        cmp.l   %a3,%a5
        jeq     fn_get.free  | no url$
        lea     8(%a3),%a5  | the parameters one at a time (TG 9.9)
        move.w  CA_GTSTR,%a2
        jsr     (%a2)
        jne     fn_get.free
| url$: as it is if it starts with n1_..n8_, else "n1_" in front and the unit is ours
        lea     0(%a6,%a1.l),%a0
        move.w  (%a0)+,%d1  | its length
        clr.w   G_AUTO(%a4)
        cmp.w   #3,%d1
        jcs     fn_get.auto
        move.b  (%a0),%d0
        or.b    #0x20,%d0
        cmp.b   #0x6e,%d0
        jne     fn_get.auto
        move.b  1(%a0),%d0
        sub.b   #0x31,%d0
        cmp.b   #7,%d0
        jhi     fn_get.auto
        cmp.b   #0x5f,2(%a0)
        jeq     fn_get.given
fn_get.auto:
        move.w  #1,G_AUTO(%a4)
fn_get.given:
        lea     G_NAME+2(%a4),%a2
        moveq   #0,%d2
        tst.w   G_AUTO(%a4)
        jeq     fn_get.copy
        move.b  #0x6e,(%a2)+
        move.b  #0x31,(%a2)+
        move.b  #0x5f,(%a2)+
        moveq   #3,%d2
fn_get.copy:
        move.w  %d1,%d0
        cmp.w   #URLMAX,%d0
        jls     fn_get.c1
        move.w  #URLMAX,%d0
fn_get.c1:
        add.w   %d0,%d2
        move.w  %d2,G_NAME(%a4)
        jra     fn_get.c3
fn_get.c2:
        move.b  (%a0)+,(%a2)+
fn_get.c3:
        dbra    %d0,fn_get.c2
| then a string is file$, a number the seconds
fn_get.parm:
        addq.l  #8,%a3
        cmp.l   G_ENDP(%a4),%a3
        jcc     fn_get.open
        lea     8(%a3),%a5
        moveq   #0x0f,%d0
        and.b   1(%a6,%a3.l),%d0  | the parameter's type: 1 = string
        cmp.b   #1,%d0
        jeq     fn_get.file
        move.w  CA_GTINT,%a2
        jsr     (%a2)
        jne     fn_get.free
        moveq   #ERR_BP,%d0
        move.w  0(%a6,%a1.l),%d1
        cmp.w   #GETMAX,%d1
        jhi     fn_get.free  | also below 0
        mulu    #50,%d1
        subq.w  #1,%d1  | 0 seconds: -1, no timeout
        jpl     fn_get.t1
        moveq   #-1,%d1
        jra     fn_get.t2
fn_get.t1:
        addq.w  #1,%d1
fn_get.t2:
        move.w  %d1,G_TIME(%a4)
        jra     fn_get.parm
fn_get.file:
        moveq   #ERR_BP,%d0
        tst.w   %d5
        jne     fn_get.free  | one file$ only
        move.w  CA_GTSTR,%a2
        jsr     (%a2)
        jne     fn_get.free
        lea     0(%a6,%a1.l),%a0
        move.w  (%a0)+,%d0
        cmp.w   #URLMAX,%d0
        jls     fn_get.f1
        move.w  #URLMAX,%d0
fn_get.f1:
        lea     G_FILE(%a4),%a2
        move.w  %d0,(%a2)+
        jra     fn_get.f3
fn_get.f2:
        move.b  (%a0)+,(%a2)+
fn_get.f3:
        dbra    %d0,fn_get.f2
        moveq   #1,%d5
        jra     fn_get.parm
| the source: n<unit>_<url>, read only; the next unit while one is in use
fn_get.open:
        lea     G_NAME(%a4),%a0
        moveq   #IO_OPEN,%d0
        moveq   #-1,%d1
        moveq   #1,%d3  | OPEN_IN: HTTP GET
        trap    #2
        tst.l   %d0
        jeq     fn_get.opened
        tst.w   G_AUTO(%a4)
        jeq     fn_get.free
        cmp.l   #ERR_IU,%d0
        jne     fn_get.free
        addq.b  #1,G_NAME+3(%a4)
        cmp.b   #0x38,G_NAME+3(%a4)
        jls     fn_get.open
        jra     fn_get.free
fn_get.opened:
        move.l  %a0,%a5
| the destination: the file (overwritten) or #1
        moveq   #1,%d1
        jbsr    basch
        tst.w   %d5
        jeq     fn_get.dest
        lea     G_FILE(%a4),%a0
        moveq   #IO_OPEN,%d0
        moveq   #-1,%d1
        moveq   #3,%d3  | new, overwrite
        trap    #2
fn_get.dest:
        tst.l   %d0
        jne     fn_get.close
        move.l  %a0,%d6
        moveq   #0,%d7
| copy until end of file
fn_get.loop:
        moveq   #IO_FSTRG,%d0
        move.w  #DATAMAX,%d2
        move.w  G_TIME(%a4),%d3  | nothing for that long: ERR.NC "not complete"
        ext.l   %d3
        move.l  %a5,%a0
        lea     G_DATA(%a4),%a1
        trap    #3
        move.l  %d0,%d4  | how it ended
        and.l   #0xffff,%d1
        jeq     fn_get.got
        cmp.l   #ERR_NC,%d4  | some came within the time: go on
        jne     fn_get.some
        moveq   #0,%d4
fn_get.some:
        add.l   %d1,%d7
        move.w  %d1,%d2
        moveq   #IO_SSTRG,%d0
        moveq   #-1,%d3
        move.l  %d6,%a0
        lea     G_DATA(%a4),%a1
        trap    #3
        tst.l   %d0
        jeq     fn_get.got
        move.l  %d0,%d4  | the destination failed
        jra     fn_get.end
fn_get.got:
        tst.l   %d4
        jeq     fn_get.loop
        cmp.l   #ERR_EF,%d4
        jne     fn_get.end
        moveq   #0,%d4  | end of file: done
fn_get.end:
        tst.w   %d5
        jeq     fn_get.close0
        move.l  %d6,%a0  | the file: close it, "1234 bytes" in #1
        moveq   #IO_CLOSE,%d0
        trap    #2
        tst.l   %d4
        jne     fn_get.close0
        moveq   #1,%d1
        jbsr    basch
        jne     fn_get.close0
        move.l  %a5,-(%a7)
        move.l  %a0,%a5
        lea     G_DATA(%a4),%a2
        move.l  %a2,%d6
        addq.l  #2,%a2
        move.l  %d7,%d0
        jbsr    decimal
        lea     t_bytes(%pc),%a1
        jbsr    cat
        jbsr    send
        move.l  (%a7)+,%a5
fn_get.close0:
        move.l  %d4,%d0
fn_get.close:
        move.l  %d0,%d4
        move.l  %a5,%a0
        moveq   #IO_CLOSE,%d0
        trap    #2
        move.l  %d4,%d0
fn_get.free:
        move.l  %d0,%d4
        move.l  %a4,%a0
        jbsr    free
        move.l  %d4,%d0
fn_get.exit:
        movem.l (%a7)+,%d4-%d7/%a4-%a5
        tst.l   %d0
        rts

t_bytes:
        .ascii " bytes"
        .byte 10, 0
        .even

| the ROM must end below $3E00 (the board's registers are at $FE00): GNU as cannot test the location
| in .if, so the Makefile checks the size of build/fnrom.rom

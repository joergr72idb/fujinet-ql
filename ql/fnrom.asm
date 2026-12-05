; fnrom.asm - the ROM of the FujiNet ROM-port board (docs/romport.md). vasm, -Fbin, position independent.
;
; At boot QDOS finds the header at $0C000 and calls the init routine below. It links
;   - the access layer: the n1_-n8_ driver (ql/fndrv.asm, included), and
;   - the physical layer: a scheduler loop task (below) that does what the job ql/fnsrv.c does in
;     phase 1 - FujiNet open/close, the queues to and from NET WRITE/STATUS/READ - through the
;     board's registers instead of ser2.
; Both share one block in the common heap (a ROM cannot hold data): fndrv's definition block, then the
; task's state and packet buffer (E_ below). On a pure QL the boot scan may meet this ROM a second
; time through the A18/A19 mirror at $CC000 (romport.md, section 5): init does nothing if an 'FNQL'
; block is in the driver list already.
;
; The task (QL Technical Guide 6.3.3): called from the scheduler loop in supervisor mode, ~50 times a
; second while jobs are busy, more often when idle; A3 = the block, A6 = system variables, at most 64
; bytes of stack, all registers free. It never waits for long: one FujiBus transaction at a time; a
; pass sends up to MAXT requests and polls SPIN times for each reply; a reply that has not come by then
; is collected on later passes (E_STATE), and dropped after TIMEOUT frames.
;
;
; SuperBASIC keywords (QDOS links them from the header before init; at the end of this file):
;   FN_INFO [#ch]          the ROM, the board, the link, and every unit in use with its state and URL
;   FN_GET url$ [,file$] [,seconds]  download: url$ to the file, or to #1 without one.
;                          "http://..." takes the first free unit, "n3_http://..." that unit. Gives up
;                          with "not complete" when nothing came for seconds (default 30, 0 = never)
;   FN_LINK                function: 1 if the board has a link to FujiNet, else 0
;
; Port registers (romport.md, section 2), always through A5 = $FE00: an absolute short $FF01 would
; sign-extend to $FFFF01, and a real QL decodes 20 address lines. Registers $FE00-$FFFF belong to the
; board: the image must stay below $FE00 (15.5K).

FNROM       equ 1
MT_ALCHP    equ $18             ; TRAP #1: allocate common heap, D1 = length, D2 = owner -> A0
MT_LSCHD    equ $1e             ; TRAP #1: link a scheduler loop task, A0 = its link ($10 in the block)
SV_DRLST    equ $44             ; system variables: the device driver list
IO_QTEST    equ $de             ; vectors (QL Technical Guide, IO.QSET): A2 = queue; keep D2/D3/A0-A2,
IO_QIN      equ $e0             ;   change A3
IO_QOUT     equ $e2
IO_QEOFV    equ $e4
MM_RECHP    equ $c2             ; release common heap, A0 = block

PORT        equ $fe00           ; the board's registers, relative to A5:
R_RX        equ $100            ;   $FF00 the next byte from FujiNet
R_STATUS    equ $101            ;   $FF01 bit 0 RXA, bit 1 TXF
R_RESET     equ $10f            ;   $FF0F both FIFOs cleared

SLIP_END    equ $c0
SLIP_ESC    equ $db
PKTMAX      equ 600
DATAMAX     equ 512
MAXT        equ 4               ; transactions a pass
SPIN        equ 1500            ; status polls for a reply within a pass (~5 ms)
QROOM       equ QINLEN-16         ; room in an empty input queue (IO.QTEST says nothing then)
TIMEOUT     equ 500             ; frames until a reply is given up (10 s, as fujibus.c)

; the task's state, after fndrv's block (DD_LEN)
E_STATE     equ DD_LEN+0        ; byte: 0 idle, else a reply is awaited
E_INF       equ DD_LEN+1        ; byte: inside a SLIP frame
E_ESC       equ DD_LEN+2        ; byte: after SLIP_ESC
E_CMD       equ DD_LEN+3        ; byte: the command of the transaction
E_SLOT      equ DD_LEN+4        ; word: its slot (offset in DD_SLOTS)
E_RXN       equ DD_LEN+6        ; word: reply bytes collected
E_T0        equ DD_LEN+8        ; long: DD_TICKS when it was sent
E_RR        equ DD_LEN+12       ; word: the slot to look at first next time
E_WAIT      equ DD_LEN+14       ; 8 words: bytes FujiNet said it holds for the unit
E_POLLT     equ DD_LEN+30       ; 8 longs: no STATUS for the unit before this tick
E_DEV       equ DD_LEN+62       ; byte: the device of the transaction
E_PKT       equ DD_LEN+64       ; the packet: request, then reply
E_END       equ E_PKT+PKTMAX

            org 0
base:       dc.l    $4afb0001
            dc.w    procs-base          ; SuperBASIC keywords (the end of this file)
            dc.w    rominit-base
            dc.w    namend-name
name:       dc.b    "FujiNet ROM port v2",10
namend:
            even

; init: user mode, A3 = ROM base, must keep A6 and restore A0/A3, at most 128 bytes of stack
rominit:    movem.l d0-d3/a0-a3,-(a7)
            moveq   #MT_INF,d0
            trap    #1                  ; A0 = system variables
            move.l  SV_DRLST(a0),a1
.find:      move.l  a1,d0
            beq     .new
            cmp.l   #'FNQL',$10(a1)     ; DD_MAGIC ($28) seen from the link ($18)
            beq     .done               ; linked already (the mirror, or an LBYTES'd fndrv)
            move.l  (a1),a1
            bra     .find
.new:       moveq   #MT_ALCHP,d0
            move.l  #E_END,d1
            moveq   #0,d2               ; owner: job 0, never removed
            trap    #1
            tst.l   d0
            bne     .done
            move.l  a0,a3
            lea     DD_LEN(a3),a1       ; the task's state starts empty
            move.w  #(E_PKT-DD_LEN)/2-1,d0
.clr:       clr.w   (a1)+
            dbra    d0,.clr
            move.l  a3,-(a7)
            bsr     setup               ; fndrv: fill in, link the driver and the poll task
            move.l  (a7)+,a3
            bset    #0,DD_FLAGS(a3)     ; the physical layer is here: fnsrv must not start
            lea     sched(pc),a1
            move.l  a1,$14(a3)
            lea     $10(a3),a0          ; the scheduler loop link
            moveq   #MT_LSCHD,d0
            trap    #1
            move.l  #PORT,a1
            move.b  R_RESET(a1),d0      ; both FIFOs empty: start in step
.done:      movem.l (a7)+,d0-d3/a0-a3
            rts

FB_NET      equ $71                 ; FujiNet's N1: (N2-N8 follow)
FB_ACK      equ $06

            include "fndrv.asm"

; =====================================================================================================
; The physical layer: the scheduler loop task. Registers inside:
;   A4 = the block (fndrv's DD_ + the task's E_), A5 = PORT, A6 = system variables,
;   A0 = the channel block, D7 = its slot (0, 4, .. 28), D5/D6 = the pass's counters.
; Subroutines use D0-D4, A1-A2 (the queue vectors keep D2/D3/A0-A2, change A3).

sched:      move.l  a3,a4
            move.l  #PORT,a5
            tst.b   E_STATE(a4)
            beq     .work
            bsr     collect             ; a reply from an earlier pass?
            tst.b   d0
            bne     .got
            move.l  DD_TICKS(a4),d0
            sub.l   E_T0(a4),d0
            cmp.l   #TIMEOUT,d0
            blo     .ret                ; still waiting
            bsr     timeout
            bra     .work
.got:       bsr     reply
.work:      moveq   #MAXT-1,d6
.next:      bsr     pick                ; sends a request if there is work
            tst.b   d0
            beq     .ret
            move.w  #SPIN-1,d5
.spin:      bsr     collect
            tst.b   d0
            bne     .done
            dbra    d5,.spin
            rts                         ; the reply comes later: E_STATE stays set
.done:      bsr     reply
            dbra    d6,.next
.ret:       rts

; ---- the channel and its state

chan:       move.w  E_SLOT(a4),d7       ; A0 = the transaction's channel block (Z set: none)
            move.l  DD_SLOTS(a4,d7.w),d0
            move.l  d0,a0
            rts

waitp:      move.w  d7,d1               ; A1 = &E_WAIT[slot]. Uses D1 only: callers keep D0 and D2
            lsr.w   #1,d1
            lea     E_WAIT(a4,d1.w),a1
            rts

pollin:     move.l  DD_TICKS(a4),d0     ; no STATUS for this unit before D1 frames from now
            add.l   d1,d0
            move.l  d0,E_POLLT(a4,d7.w)
            rts

qeof:       move.l  CH_QIN(a0),a2       ; end of file into the channel's input queue
            move.w  IO_QEOFV,a1
            jmp     (a1)

release:    clr.l   DD_SLOTS(a4,d7.w)   ; the unit is free; the channel block goes back to the heap
            bsr     waitp
            clr.w   (a1)
            move.w  MM_RECHP,a1
            jmp     (a1)

; ---- pick the next work, round robin from E_RR; D0 = 1 when a request went out

pick:       moveq   #7,d4
            move.w  E_RR(a4),d7
.slot:      move.l  DD_SLOTS(a4,d7.w),d0
            beq     .skip
            move.l  d0,a0
            move.b  CH_STATE(a0),d0
            cmp.b   #ST_OPENING,d0
            beq     do_open
            cmp.b   #ST_OPEN,d0
            beq     .open
            cmp.b   #ST_CLOSING,d0
            beq     .closing
.skip:      addq.w  #4,d7
            and.w   #31,d7
            dbra    d4,.slot
            moveq   #0,d0
            rts
.open:      move.l  CH_QOUT(a0),a2      ; something to send?
            move.w  IO_QTEST,a1
            jsr     (a1)
            tst.l   d0
            beq     do_write
            bsr     waitp               ; FujiNet holds bytes for us, and the input queue has room?
            tst.w   (a1)
            beq     .poll
            move.l  CH_QIN(a0),a2
            move.w  IO_QTEST,a1
            jsr     (a1)                ; D2 = free space - but only if the queue holds bytes:
            tst.l   d0                  ;   empty (ERR.NC) leaves D2 as it was
            beq     .room
            move.w  #QROOM,d2
.room:      tst.w   d2
            bne     do_read
            bra     .skip
.poll:      move.l  DD_TICKS(a4),d0
            cmp.l   E_POLLT(a4,d7.w),d0
            blo     .skip
            bra     do_status
.closing:   tst.b   CH_NETOPEN(a0)
            beq     .gone
            move.l  CH_QOUT(a0),a2      ; send what is left, then NET CLOSE
            move.w  IO_QTEST,a1
            jsr     (a1)
            tst.l   d0
            beq     do_write
            bra     do_close
.gone:      bsr     release             ; never opened at FujiNet: just free it
            bra     .skip

; ---- the requests: pkt[0..5] header, then parameters and payload; D3 = the length so far

begin:      move.w  d7,E_SLOT(a4)       ; D0 = command, D1 = first descriptor
            move.b  d0,E_CMD(a4)
            lea     E_PKT(a4),a1
            move.b  CH_UNIT(a0),d2
            add.b   #FB_NET-1,d2
            move.b  d2,E_DEV(a4)
            move.b  d2,(a1)
            move.b  d0,1(a1)
            move.b  d1,5(a1)
            moveq   #6,d3
            rts

do_open:    moveq   #'O',d0
            moveq   #2,d1               ; two 1-byte parameters
            bsr     begin
            move.b  CH_MODE(a0),6(a1)
            clr.b   7(a1)               ; no translation
            move.w  CH_URLLEN(a0),d0    ; the devicespec and its 0
            lea     CH_URL(a0),a2
            lea     8(a1),a1
            moveq   #8,d3
.copy:      move.b  (a2)+,(a1)+
            addq.w  #1,d3
            dbra    d0,.copy
            bra     go

do_write:   moveq   #'W',d0
            moveq   #5,d1               ; one 2-byte parameter
            bsr     begin
            moveq   #8,d3
            move.w  #DATAMAX-1,d4
.take:      move.l  CH_QOUT(a0),a2
            move.w  IO_QOUT,a1
            jsr     (a1)                ; D1 = the byte
            tst.l   d0
            bne     .taken
            lea     E_PKT(a4),a1
            move.b  d1,0(a1,d3.w)
            addq.w  #1,d3
            dbra    d4,.take
.taken:     lea     E_PKT(a4),a1
            move.w  d3,d0
            subq.w  #8,d0
            move.b  d0,6(a1)
            lsr.w   #8,d0
            move.b  d0,7(a1)
            bra     go

do_status:  moveq   #'S',d0
            moveq   #0,d1
            bsr     begin
            bra     go

do_read:    bsr     waitp               ; min(waiting at FujiNet, room here, DATAMAX); D2 = room
            move.w  (a1),d4
            cmp.w   d2,d4
            bls     .r1
            move.w  d2,d4
.r1:        cmp.w   #DATAMAX,d4
            bls     .r2
            move.w  #DATAMAX,d4
.r2:        moveq   #'R',d0
            moveq   #5,d1
            bsr     begin
            move.b  d4,6(a1)
            lsr.w   #8,d4
            move.b  d4,7(a1)
            moveq   #8,d3
            bra     go

do_close:   moveq   #'C',d0
            moveq   #0,d1
            bsr     begin
            ; fall into go

; ---- go: length, checksum, SLIP out through the port; then wait for the reply
go:         lea     E_PKT(a4),a1
            move.b  d3,2(a1)
            move.w  d3,d0
            lsr.w   #8,d0
            move.b  d0,3(a1)
            clr.b   4(a1)
            bsr     csum
            move.b  d0,4(a1)
            move.b  R_RESET(a5),d0      ; nothing stale in the FIFOs
            clr.b   E_INF(a4)
            clr.b   E_ESC(a4)
            clr.w   E_RXN(a4)
            move.w  #SLIP_END,d1
            bsr     put
            lea     E_PKT(a4),a2
            move.w  d3,d4
            subq.w  #1,d4
.byte:      move.b  (a2)+,d1
            cmp.b   #SLIP_END,d1
            bne     .notend
            move.w  #SLIP_ESC,d1
            bsr     put
            move.b  #$dc,d1
            bra     .put
.notend:    cmp.b   #SLIP_ESC,d1
            bne     .put
            bsr     put
            move.b  #$dd,d1
.put:       bsr     put
            dbra    d4,.byte
            move.w  #SLIP_END,d1
            bsr     put
            move.l  DD_TICKS(a4),E_T0(a4)
            st      E_STATE(a4)
            addq.w  #4,d7               ; the next pick starts after this unit
            and.w   #31,d7
            move.w  d7,E_RR(a4)
            moveq   #1,d0
            rts

put:        btst    #1,R_STATUS(a5)     ; TX FIFO full: wait (the board empties it at USB speed)
            bne     put
            and.w   #$ff,d1
            move.b  0(a5,d1.w),d0       ; the read of $FE00+b sends b
            rts

; the 8-bit sum with the carry folded back in, over D3 bytes of E_PKT -> D0. Uses D1, D2, A2 only
; (keeps A1, D3, D4): (s >> 8) + (s & $FF) is s - $FF once s passes $FF.
csum:       moveq   #0,d0
            moveq   #0,d1
            lea     E_PKT(a4),a2
            move.w  d3,d2
            subq.w  #1,d2
.add:       move.b  (a2)+,d1
            add.w   d1,d0
            cmp.w   #$ff,d0
            bls     .ok
            sub.w   #$ff,d0
.ok:        dbra    d2,.add
            rts

; ---- collect: reply bytes from the port, SLIP-decoded into E_PKT. D0 = 1 when a frame is complete
collect:    btst    #0,R_STATUS(a5)
            beq     .none
            moveq   #0,d1
            move.b  R_RX(a5),d1
            tst.b   E_INF(a4)
            bne     .in
            cmp.b   #SLIP_END,d1        ; before the frame: wait for its start
            bne     collect
            st      E_INF(a4)
            clr.w   E_RXN(a4)
            clr.b   E_ESC(a4)
            bra     collect
.in:        cmp.b   #SLIP_END,d1
            bne     .data
            tst.w   E_RXN(a4)
            beq     collect             ; an empty frame
            clr.b   E_INF(a4)
            moveq   #1,d0
            rts
.data:      tst.b   E_ESC(a4)
            beq     .plain
            clr.b   E_ESC(a4)
            cmp.b   #$dc,d1
            bne     .esc
            move.b  #SLIP_END,d1
            bra     .store
.esc:       move.b  #SLIP_ESC,d1
            bra     .store
.plain:     cmp.b   #SLIP_ESC,d1
            bne     .store
            st      E_ESC(a4)
            bra     collect
.store:     move.w  E_RXN(a4),d2
            cmp.w   #PKTMAX,d2
            bhs     collect
            lea     E_PKT(a4),a2
            move.b  d1,0(a2,d2.w)
            addq.w  #1,E_RXN(a4)
            bra     collect
.none:      moveq   #0,d0
            rts

; ---- timeout: no reply. Start in step again; an open that got no answer has failed.
timeout:    clr.b   E_STATE(a4)
            move.b  R_RESET(a5),d0
            bsr     chan
            beq     .t9
            bsr     waitp
            clr.w   (a1)
            cmp.b   #'O',E_CMD(a4)
            bne     .t1
            move.b  #ST_FAILED,CH_STATE(a0)
            bra     qeof
.t1:        cmp.b   #'C',E_CMD(a4)
            beq     release
.t9:        rts

; ---- reply: check the frame (length, device, checksum), find the payload, act on it
reply:      clr.b   E_STATE(a4)
            move.w  E_RXN(a4),d3
            lea     E_PKT(a4),a1
            moveq   #0,d4               ; D4.b = 1: ACK
            cmp.w   #6,d3
            blo     .act
            moveq   #0,d0
            move.b  3(a1),d0
            lsl.w   #8,d0
            move.b  2(a1),d0
            cmp.w   d3,d0
            bne     .act
            move.b  E_DEV(a4),d0
            cmp.b   (a1),d0
            bne     .act
            move.b  4(a1),-(a7)
            clr.b   4(a1)
            bsr     csum
            cmp.b   (a7)+,d0
            bne     .act
            cmp.b   #FB_ACK,1(a1)
            bne     .act
            moveq   #1,d4
            ; the payload: after the descriptors and the parameter bytes they announce
            lea     ptab(pc),a2
            moveq   #6,d2               ; D2 = position
            moveq   #0,d1
            move.b  5(a1),d0
            moveq   #0,d1
.desc:      moveq   #7,d3
            and.b   d0,d3
            add.b   0(a2,d3.w),d1
            btst    #7,d0
            beq     .descd
            move.b  0(a1,d2.w),d0
            addq.w  #1,d2
            bra     .desc
.descd:     add.w   d1,d2
            move.w  E_RXN(a4),d3
            sub.w   d2,d3               ; D3 = payload bytes
            bpl     .act
            moveq   #0,d4               ; announced more than came: bad
.act:       bsr     chan
            beq     .r9
            move.b  E_CMD(a4),d0
            cmp.b   #'O',d0
            beq     .open
            cmp.b   #'S',d0
            beq     .status
            cmp.b   #'R',d0
            beq     .read
            cmp.b   #'C',d0
            beq     release
.r9:        rts                         ; WRITE: nothing to do
.open:      tst.b   d4
            beq     .fail
            move.b  #1,CH_NETOPEN(a0)   ; 1 = open, 2 = data came
            move.b  #ST_OPEN,CH_STATE(a0)
            clr.l   E_POLLT(a4,d7.w)
            rts
.fail:      move.b  #ST_FAILED,CH_STATE(a0)
            bra     qeof
.status:    moveq   #10,d1              ; NAK or broken: ask again in 10 frames
            tst.b   d4
            beq     pollin
            cmp.w   #4,d3
            blo     pollin
            lea     E_PKT(a4),a2
            add.w   d2,a2               ; payload: waiting (16 bit LE), connected, error
            cmp.b   #1,CH_NETOPEN(a0)   ; an error before any data (HTTP 404: 170, TCP refused: 200)
            bne     .sok                ;   means the open failed; EOF (136) is no error
            move.b  3(a2),d0
            cmp.b   #$80,d0
            blo     .sok
            cmp.b   #136,d0
            beq     .sok
            bsr     waitp
            clr.w   (a1)
            bra     .fail
.sok:       moveq   #0,d0
            move.b  1(a2),d0
            lsl.w   #8,d0
            move.b  (a2),d0
            bsr     waitp
            move.w  d0,(a1)
            bne     .s9
            moveq   #1,d1               ; nothing waits: ask again next frame
            tst.b   2(a2)
            bne     pollin
            cmp.b   #ST_OPEN,CH_STATE(a0)
            bne     .s9                 ; closing anyway
            move.b  #ST_EOF,CH_STATE(a0)
            bra     qeof                ; connection gone and nothing left: end of file
.s9:        rts
.read:      bsr     waitp
            tst.b   d4
            beq     .rnak
            move.w  (a1),d0             ; FujiNet holds that many less
            sub.w   d3,d0
            bcc     .rw
            moveq   #0,d0
.rw:        move.w  d0,(a1)
            clr.l   E_POLLT(a4,d7.w)    ; more may be there: ask at once
            subq.w  #1,d3
            bmi     .r9
            move.b  #2,CH_NETOPEN(a0)
            move.l  a5,-(a7)            ; A5 (the port) points into the payload for a while
            lea     E_PKT(a4),a5
            add.w   d2,a5
.give:      moveq   #0,d1
            move.b  (a5)+,d1
            move.l  CH_QIN(a0),a2
            move.w  IO_QIN,a1
            jsr     (a1)
            dbra    d3,.give
            move.l  (a7)+,a5
            rts
.rnak:      clr.w   (a1)
            moveq   #10,d1
            bra     pollin

ptab:       dc.b    0,1,2,3,4,2,4,4     ; parameter bytes per descriptor (FujiBusPacket)
            even

; =====================================================================================================
; SuperBASIC keywords (QL Technical Guide 9.7-9.11, 16.0). Called by the interpreter in user mode:
; A6 = the SuperBASIC area (everything in it is A6-relative and may move during a trap), A3/A5 = the
; parameters' name table entries, D0 = the error code back. Text and data go through a buffer in the
; common heap, so traps never see an address inside the SuperBASIC area.

BV_CHBAS    equ $30             ; SuperBASIC variables (A6-relative): the channel table
BV_CHP      equ $34             ;   its end
BV_RIP      equ $58             ;   the arithmetic stack
CH_LENCH    equ $28             ; one channel table entry
CA_GTINT    equ $112            ; vectors: parameters to the arithmetic stack
CA_GTSTR    equ $116
BV_CHRIX    equ $11a            ;   room on the arithmetic stack
UT_MTEXT    equ $d0             ;   text (A1: word length + bytes) to channel A0
MT_RECHP    equ $19
IO_OPEN     equ $01             ; TRAP #2
IO_CLOSE    equ $02
IO_FSTRG    equ $03             ; TRAP #3
IO_SSTRG    equ $07
ERR_NC      equ -1
ERR_NO      equ -6
ERR_EF      equ -10
ERR_BP      equ -15
R_VERSION   equ $106            ; $FF06 the board's interface version

procs:      dc.w    2
            dc.w    fn_info-*
            dc.b    7,"FN_INFO"
            even
            dc.w    fn_get-*
            dc.b    6,"FN_GET"
            even
            dc.w    0
            dc.w    1
            dc.w    fn_link-*
            dc.b    7,"FN_LINK"
            even
            dc.w    0

; ---- helpers

; D1 = a SuperBASIC channel number -> A0 = its channel ID. D0 = 0 or ERR.NO
basch:      and.l   #$ffff,d1
            mulu    #CH_LENCH,d1
            add.l   BV_CHBAS(a6),d1
            cmp.l   BV_CHP(a6),d1
            bhs     .no
            move.l  0(a6,d1.l),a0
            move.l  a0,d0
            bmi     .no                 ; closed
            moveq   #0,d0
            rts
.no:        moveq   #ERR_NO,d0
            rts

; -> A4 = the driver block (via the 'FNQL' magic in the driver list). D0 = 0 or ERR.NF
findblk:    moveq   #MT_INF,d0
            trap    #1
            move.l  SV_DRLST(a0),a4
.f:         move.l  a4,d0
            beq     .none
            cmp.l   #'FNQL',$10(a4)
            beq     .got
            move.l  (a4),a4
            bra     .f
.got:       lea     -$18(a4),a4
            moveq   #0,d0
            rts
.none:      moveq   #ERR_NF,d0
            rts

; D1 = bytes -> A0 = a buffer in the common heap, owned by the calling job. D0 = error
alloc:      moveq   #MT_ALCHP,d0
            moveq   #-1,d2
            trap    #1
            tst.l   d0
            rts

free:       moveq   #MT_RECHP,d0        ; A0 = the buffer
            trap    #1
            rts

; append the 0-terminated text at A1 at A2
cat:        move.b  (a1)+,(a2)+
            bne     cat
            subq.l  #1,a2
            rts

; append D0.l in decimal at A2. Uses D0-D3
decimal:    moveq   #0,d3               ; digits on the stack
.div:       moveq   #0,d1               ; D0 / 10 in two steps (DIVU gives 16-bit quotients)
            move.w  d0,d1
            clr.w   d0
            swap    d0
            divu    #10,d0              ; remainder:quotient of the high word
            move.w  d0,d2
            move.w  d1,d0
            divu    #10,d0              ; remainder:quotient of (remainder, low word)
            move.l  d0,d1
            swap    d1                  ; D1.w = the digit
            swap    d2
            move.w  d0,d2
            move.l  d2,d0               ; the quotient
            add.b   #'0',d1
            move.w  d1,-(a7)
            addq.w  #1,d3
            tst.l   d0
            bne     .div
            subq.w  #1,d3
.out:       move.w  (a7)+,d1
            move.b  d1,(a2)+
            dbra    d3,.out
            rts

; send the text built at D6+2 .. A2 to channel A5: the length goes in front
send:       move.l  d6,a1
            move.l  a2,d0
            sub.l   a1,d0
            subq.w  #2,d0
            move.w  d0,(a1)
            move.l  a5,a0
            move.w  UT_MTEXT,a2
            jmp     (a2)

; ---- FN_LINK: 1 if the board has a link to FujiNet
fn_link:    moveq   #ERR_BP,d0
            cmp.l   a3,a5
            bne     .ret                ; no parameters
            moveq   #0,d4
            move.l  #PORT,a0
            btst    #6,R_STATUS(a0)
            beq     .val
            moveq   #1,d4
.val:       moveq   #2,d1               ; an integer on the arithmetic stack
            move.w  BV_CHRIX,a2
            jsr     (a2)
            move.l  BV_RIP(a6),a1
            subq.l  #2,a1
            move.w  d4,0(a6,a1.l)
            move.l  a1,BV_RIP(a6)
            moveq   #3,d4               ; integer
            moveq   #0,d0
.ret:       rts

; ---- FN_INFO [#ch]: D6 = the line buffer, A4 = the block, A5 = the channel, D7 = the slot, D5 = units
LBUF        equ     2+16+URLMAX+2

fn_info:    movem.l d4-d7/a4-a5,-(a7)
            moveq   #1,d1               ; #1 unless a channel is given
            cmp.l   a3,a5
            beq     .ch
            move.w  CA_GTINT,a2
            jsr     (a2)
            bne     .exit
            moveq   #ERR_BP,d0
            cmp.w   #1,d3
            bne     .exit
            move.w  0(a6,a1.l),d1
.ch:        bsr     basch
            bne     .exit
            move.l  a0,a5
            bsr     findblk
            bne     .exit
            move.l  #LBUF,d1
            bsr     alloc
            bne     .exit
            move.l  a0,d6
            lea     2(a0),a2            ; "FujiNet ROM port v2, board v1, link up"
            lea     name(pc),a1
            moveq   #namend-name-2,d0
.nm:        move.b  (a1)+,(a2)+
            dbra    d0,.nm
            lea     t_board(pc),a1
            bsr     cat
            move.l  #PORT,a0
            moveq   #0,d0
            move.b  R_VERSION(a0),d0
            bsr     decimal
            lea     t_up(pc),a1
            move.l  #PORT,a0
            btst    #6,R_STATUS(a0)
            bne     .link
            lea     t_down(pc),a1
.link:      bsr     cat
            bsr     send
            moveq   #0,d5
            moveq   #0,d7
.unit:      move.l  d6,a2               ; "N1: open     TCP://127.0.0.1:6801/"
            addq.l  #2,a2
            trap    #0                  ; supervisor mode: the task cannot release the channel now
            move.l  DD_SLOTS(a4,d7.w),d0
            beq     .free
            move.l  d0,a0
            move.b  #'N',(a2)+
            move.b  CH_UNIT(a0),d0
            add.b   #'0',d0
            move.b  d0,(a2)+
            move.b  #':',(a2)+
            move.b  #' ',(a2)+
            moveq   #0,d0
            move.b  CH_STATE(a0),d0
            cmp.b   #ST_CLOSING,d0
            bls     .st
            moveq   #0,d0
.st:        lsl.w   #3,d0
            lea     t_state(pc),a1
            add.w   d0,a1
            moveq   #7,d0
.sc:        move.b  (a1)+,(a2)+
            dbra    d0,.sc
            lea     CH_URL+3(a0),a1     ; the URL after "N1:"
            move.w  CH_URLLEN(a0),d0
            subq.w  #4,d0
            bmi     .lf
.uc:        move.b  (a1)+,(a2)+
            dbra    d0,.uc
.lf:        move.b  #10,(a2)+
            and.w   #$dfff,sr           ; user mode again
            addq.w  #1,d5
            bsr     send
            bra     .next
.free:      and.w   #$dfff,sr
.next:      addq.w  #4,d7
            cmp.w   #32,d7
            blo     .unit
            tst.w   d5
            bne     .done
            move.l  d6,a2
            addq.l  #2,a2
            lea     t_none(pc),a1
            bsr     cat
            bsr     send
.done:      move.l  d6,a0
            bsr     free
            moveq   #0,d0
.exit:      movem.l (a7)+,d4-d7/a4-a5
            tst.l   d0
            rts

t_board:    dc.b    ", board v",0
t_up:       dc.b    ", link up",10,0
t_down:     dc.b    ", link down",10,0
t_none:     dc.b    "no units in use",10,0
t_state:    dc.b    "?       opening open    eof     failed  closing "
            even

;---- FN_GET url$ [,file$] [,seconds]: the buffer (A4) holds the names, the data and the settings.
; D5 = 1: to a file, D6 = the destination, A5 = the source, D7 = bytes copied. seconds: give up when
; nothing came for that long (default GETIDLE, 0 = wait for ever); the rest stays in the file.
G_NAME      equ     0                   ; word length, "n1_" + the URL
G_FILE      equ     G_NAME+4+URLMAX
G_DATA      equ     G_FILE+2+URLMAX
G_TIME      equ     G_DATA+DATAMAX      ; word: the idle timeout in frames, -1 = none
G_AUTO      equ     G_TIME+2            ; word: 1 = the unit is ours to choose
G_ENDP      equ     G_AUTO+2            ; long: A5 of the call (the last parameter)
G_LEN       equ     G_ENDP+4
GETIDLE     equ     30                  ; seconds
GETMAX      equ     600                 ; seconds: the most a word of frames holds

fn_get:     movem.l d4-d7/a4-a5,-(a7)
            move.l  #G_LEN,d1           ; the buffer first: CA.GTSTR's strings are only good until a trap
            bsr     alloc
            bne     .exit
            move.l  a0,a4
            move.l  a5,G_ENDP(a4)       ; the CA. routines smash D4/D6: the state lives in the buffer
            move.w  #GETIDLE*50,G_TIME(a4)
            moveq   #0,d5
            moveq   #ERR_BP,d0
            cmp.l   a3,a5
            beq     .free               ; no url$
            lea     8(a3),a5            ; the parameters one at a time (TG 9.9)
            move.w  CA_GTSTR,a2
            jsr     (a2)
            bne     .free
            ; url$: as it is if it starts with n1_..n8_, else "n1_" in front and the unit is ours
            lea     0(a6,a1.l),a0
            move.w  (a0)+,d1            ; its length
            clr.w   G_AUTO(a4)
            cmp.w   #3,d1
            blo     .auto
            move.b  (a0),d0
            or.b    #$20,d0
            cmp.b   #'n',d0
            bne     .auto
            move.b  1(a0),d0
            sub.b   #'1',d0
            cmp.b   #7,d0
            bhi     .auto
            cmp.b   #'_',2(a0)
            beq     .given
.auto:      move.w  #1,G_AUTO(a4)
.given:     lea     G_NAME+2(a4),a2
            moveq   #0,d2
            tst.w   G_AUTO(a4)
            beq     .copy
            move.b  #'n',(a2)+
            move.b  #'1',(a2)+
            move.b  #'_',(a2)+
            moveq   #3,d2
.copy:      move.w  d1,d0
            cmp.w   #URLMAX,d0
            bls     .c1
            move.w  #URLMAX,d0
.c1:        add.w   d0,d2
            move.w  d2,G_NAME(a4)
            bra     .c3
.c2:        move.b  (a0)+,(a2)+
.c3:        dbra    d0,.c2
            ; then a string is file$, a number the seconds
.parm:      addq.l  #8,a3
            cmp.l   G_ENDP(a4),a3
            bhs     .open
            lea     8(a3),a5
            moveq   #$0f,d0
            and.b   1(a6,a3.l),d0       ; the parameter's type: 1 = string
            cmp.b   #1,d0
            beq     .file
            move.w  CA_GTINT,a2
            jsr     (a2)
            bne     .free
            moveq   #ERR_BP,d0
            move.w  0(a6,a1.l),d1
            cmp.w   #GETMAX,d1
            bhi     .free               ; also below 0
            mulu    #50,d1
            subq.w  #1,d1               ; 0 seconds: -1, no timeout
            bpl     .t1
            moveq   #-1,d1
            bra     .t2
.t1:        addq.w  #1,d1
.t2:        move.w  d1,G_TIME(a4)
            bra     .parm
.file:      moveq   #ERR_BP,d0
            tst.w   d5
            bne     .free               ; one file$ only
            move.w  CA_GTSTR,a2
            jsr     (a2)
            bne     .free
            lea     0(a6,a1.l),a0
            move.w  (a0)+,d0
            cmp.w   #URLMAX,d0
            bls     .f1
            move.w  #URLMAX,d0
.f1:        lea     G_FILE(a4),a2
            move.w  d0,(a2)+
            bra     .f3
.f2:        move.b  (a0)+,(a2)+
.f3:        dbra    d0,.f2
            moveq   #1,d5
            bra     .parm
            ; the source: n<unit>_<url>, read only; the next unit while one is in use
.open:      lea     G_NAME(a4),a0
            moveq   #IO_OPEN,d0
            moveq   #-1,d1
            moveq   #1,d3               ; OPEN_IN: HTTP GET
            trap    #2
            tst.l   d0
            beq     .opened
            tst.w   G_AUTO(a4)
            beq     .free
            cmp.l   #ERR_IU,d0
            bne     .free
            addq.b  #1,G_NAME+3(a4)
            cmp.b   #'8',G_NAME+3(a4)
            bls     .open
            bra     .free
.opened:    move.l  a0,a5
            ; the destination: the file (overwritten) or #1
            moveq   #1,d1
            bsr     basch
            tst.w   d5
            beq     .dest
            lea     G_FILE(a4),a0
            moveq   #IO_OPEN,d0
            moveq   #-1,d1
            moveq   #3,d3               ; new, overwrite
            trap    #2
.dest:      tst.l   d0
            bne     .close
            move.l  a0,d6
            moveq   #0,d7
            ; copy until end of file
.loop:      moveq   #IO_FSTRG,d0
            move.w  #DATAMAX,d2
            move.w  G_TIME(a4),d3       ; nothing for that long: ERR.NC "not complete"
            ext.l   d3
            move.l  a5,a0
            lea     G_DATA(a4),a1
            trap    #3
            move.l  d0,d4               ; how it ended
            and.l   #$ffff,d1
            beq     .got
            cmp.l   #ERR_NC,d4          ; some came within the time: go on
            bne     .some
            moveq   #0,d4
.some:
            add.l   d1,d7
            move.w  d1,d2
            moveq   #IO_SSTRG,d0
            moveq   #-1,d3
            move.l  d6,a0
            lea     G_DATA(a4),a1
            trap    #3
            tst.l   d0
            beq     .got
            move.l  d0,d4               ; the destination failed
            bra     .end
.got:       tst.l   d4
            beq     .loop
            cmp.l   #ERR_EF,d4
            bne     .end
            moveq   #0,d4               ; end of file: done
.end:       tst.w   d5
            beq     .close0
            move.l  d6,a0               ; the file: close it, "1234 bytes" in #1
            moveq   #IO_CLOSE,d0
            trap    #2
            tst.l   d4
            bne     .close0
            moveq   #1,d1
            bsr     basch
            bne     .close0
            move.l  a5,-(a7)
            move.l  a0,a5
            lea     G_DATA(a4),a2
            move.l  a2,d6
            addq.l  #2,a2
            move.l  d7,d0
            bsr     decimal
            lea     t_bytes(pc),a1
            bsr     cat
            bsr     send
            move.l  (a7)+,a5
.close0:    move.l  d4,d0
.close:     move.l  d0,d4
            move.l  a5,a0
            moveq   #IO_CLOSE,d0
            trap    #2
            move.l  d4,d0
.free:      move.l  d0,d4
            move.l  a4,a0
            bsr     free
            move.l  d4,d0
.exit:      movem.l (a7)+,d4-d7/a4-a5
            tst.l   d0
            rts

t_bytes:    dc.b    " bytes",10,0
            even

            if      *>$3e00
            fail    "the ROM reaches the board's registers at $FE00"
            endif

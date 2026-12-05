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
            dc.w    0                   ; no BASIC procedures (yet)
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
            st      CH_NETOPEN(a0)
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
            moveq   #0,d0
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

            if      *>$3e00
            fail    "the ROM reaches the board's registers at $FE00"
            endif

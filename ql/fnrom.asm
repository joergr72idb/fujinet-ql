; fnrom.asm - the ROM of the FujiNet ROM-port board (docs/romport.md). vasm, -Fbin, position independent.
;
; At boot QDOS finds the header at $0C000 and calls the init routine below: it links the n1_-n8_ driver
; (ql/fndrv.asm, included) with its definition block in the common heap - a ROM cannot hold it. On a pure
; QL the boot scan may meet this ROM a second time through the A18/A19 mirror at $CC000 (romport.md,
; section 5): the driver is linked only if no 'FNQL' block is in the driver list yet.
;
; The physical layer is still the job ql/fnsrv.c, built for the port (make: build/ql/fnsrvp), started
; with EXEC win1_fnsrvp. Later it moves into this ROM as a scheduler task.
;
; Registers $FE00-$FFFF belong to the board: the image must stay below $FE00 (15.5K).

FNROM       equ 1
MT_ALCHP    equ $18             ; TRAP #1: allocate common heap, D1 = length, D2 = owner -> A0
SV_DRLST    equ $44             ; system variables: the device driver list

            org 0
base:       dc.l    $4afb0001
            dc.w    0                   ; no BASIC procedures (yet)
            dc.w    rominit-base
            dc.w    namend-name
name:       dc.b    "FujiNet ROM port v1",10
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
            move.l  #DD_LEN,d1
            moveq   #0,d2               ; owner: job 0, never removed
            trap    #1
            tst.l   d0
            bne     .done
            move.l  a0,a3
            bsr     setup
.done:      movem.l (a7)+,d0-d3/a0-a3
            rts

            include "fndrv.asm"

            if      *>$3e00
            fail    "the ROM reaches the board's registers at $FE00"
            endif

; fnq.s - the helper job's (fnsrv) side of the queues of fndrv's channels. as68 (C68).
; Queue operations run in supervisor mode (TRAP #0): the access layer of fndrv is atomic, so
; with this both sides never meet halfway (QL Technical Guide 2.2.3). Back to user mode with
; ANDI #$DFFF,SR. The vectored routines need A6 = system variables.
; C68: arguments on the stack (4 bytes each), result in D0, D2-D7/A2-A6 preserved.

        .text
        .globl  _fnq_find
        .globl  _fnq_take
        .globl  _fnq_give
        .globl  _fnq_space
        .globl  _fnq_eof
        .globl  _fnq_state
        .globl  _fnq_release

; long fnq_find(void) - the driver definition block of fndrv ('FNQL'), or 0
_fnq_find:
        movem.l d2-d3/a2-a3,-(a7)
        moveq   #0,d0
        trap    #1                      ; MT.INF: A0 = system variables
        lea     sysvars,a1
        move.l  a0,(a1)
        move.l  $44(a0),a1              ; SV_DRLST: the first driver link
find1:  move.l  a1,d0
        beq     find9
        cmp.l   #$464E514C,$10(a1)      ; 'FNQL' at $28 of the block = $10 of the link
        beq     find2
        move.l  (a1),a1
        bra     find1
find2:  sub.l   #$18,d0
find9:  movem.l (a7)+,d2-d3/a2-a3
        rts

; long fnq_take(char *ch, char *buf, long max) - bytes out of the output queue, how many
_fnq_take:
        movem.l d2-d4/a2-a6,-(a7)
        move.l  36(a7),a0
        move.l  40(a7),a5
        move.l  44(a7),d4
        moveq   #0,d3
        move.l  sysvars,a6
        trap    #0
take1:  cmp.l   d4,d3
        bge     take9
        move.l  $1C(a0),a2              ; CH_QOUT
        move.w  $E2,a4                  ; IO.QOUT
        jsr     (a4)
        tst.l   d0
        bne     take9
        move.b  d1,(a5)+
        addq.l  #1,d3
        bra     take1
take9:  andi.w  #$DFFF,sr
        move.l  d3,d0
        movem.l (a7)+,d2-d4/a2-a6
        rts

; long fnq_give(char *ch, char *buf, long n) - bytes into the input queue, how many fitted
_fnq_give:
        movem.l d2-d4/a2-a6,-(a7)
        move.l  36(a7),a0
        move.l  40(a7),a5
        move.l  44(a7),d4
        moveq   #0,d3
        move.l  sysvars,a6
        trap    #0
give1:  cmp.l   d4,d3
        bge     give9
        moveq   #0,d1
        move.b  (a5),d1
        move.l  $18(a0),a2              ; CH_QIN
        move.w  $E0,a4                  ; IO.QIN
        jsr     (a4)
        tst.l   d0
        bne     give9
        addq.l  #1,a5
        addq.l  #1,d3
        bra     give1
give9:  andi.w  #$DFFF,sr
        move.l  d3,d0
        movem.l (a7)+,d2-d4/a2-a6
        rts

; long fnq_space(char *ch) - free bytes in the input queue (IO.QTEST: D2)
_fnq_space:
        movem.l d2-d3/a2-a6,-(a7)
        move.l  32(a7),a0
        move.l  sysvars,a6
        trap    #0
        move.l  $18(a0),a2
        move.w  $DE,a4                  ; IO.QTEST: D2 = free space, but only if the queue holds bytes
        jsr     (a4)
        andi.w  #$DFFF,sr
        tst.l   d0
        beq     space1
        move.w  #2032,d2                ; empty (ERR.NC): nearly all of fndrv's 2048 (QINLEN-16)
space1: moveq   #0,d0
        move.w  d2,d0
        movem.l (a7)+,d2-d3/a2-a6
        rts

; void fnq_eof(char *ch) - end of file into the input queue
_fnq_eof:
        movem.l d2-d3/a2-a6,-(a7)
        move.l  32(a7),a0
        move.l  sysvars,a6
        trap    #0
        move.l  $18(a0),a2
        move.w  $E4,a4                  ; IO.QEOF
        jsr     (a4)
        andi.w  #$DFFF,sr
        movem.l (a7)+,d2-d3/a2-a6
        rts

; void fnq_state(char *ch, long state) - the channel's new state, unless the program has closed it
; meanwhile (ST_CLOSING = 5): the job must not lose that, or the unit stays in use for ever
_fnq_state:
        move.l  4(a7),a0
        move.l  8(a7),d1
        trap    #0
        cmpi.b  #5,$21(a0)              ; CH_STATE
        beq     state9
        move.b  d1,$21(a0)
state9: andi.w  #$DFFF,sr
        rts

; void fnq_release(long *slot, char *ch) - free the slot, release the channel block (MM.RECHP)
_fnq_release:
        movem.l d2-d3/a2-a6,-(a7)
        move.l  32(a7),a1
        move.l  36(a7),a0
        move.l  sysvars,a6
        trap    #0
        clr.l   (a1)
        move.w  $C2,a4                  ; MM.RECHP
        jsr     (a4)
        andi.w  #$DFFF,sr
        movem.l (a7)+,d2-d3/a2-a6
        rts

        .data
sysvars:
        .long   0

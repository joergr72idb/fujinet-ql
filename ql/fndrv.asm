; fndrv.asm - QDOS device driver N1_ .. N8_ for FujiNet (access layer). vasm, Motorola syntax, -Fbin.
;
; Load and link it from SuperBASIC (no Toolkit II needed):
;     a=RESPR(2048): LBYTES win1_fndrv_bin,a: CALL a
; then start the physical layer (phase 1: the helper job, ql/fnsrv.c):
;     EXEC win1_fnsrv
; and use it like any serial device:
;     OPEN #3,"n1_tcp://host:port/": PRINT #3,"hello": INPUT #3,a$: CLOSE #3
;     OPEN_IN #4,"n2_http://host/file.txt": INPUT #4,a$: CLOSE #4
;
; Device name: n<unit>_<url>, unit 1-8 = FujiNet's N1:-N8: (device $71-$78). The URL goes to FujiNet as
; "N<unit>:<url>" with the scheme in upper case. The open mode follows the QDOS access code:
;     OPEN (0, 1 OPEN_IN reads)  OPEN = 12 read/write, OPEN_IN = 4 read (HTTP GET),
;     OPEN_NEW / OPEN_OVER = 8 write (HTTP PUT/POST)
;
; How it works (QL Technical Guide, sections 6 and 16): this is only the access layer. Each channel
; has an input and an output queue (CH_QIN/CH_QOUT), and every serial I/O call (PRINT, INPUT,
; INKEY$, ...) is served from them by the system routine IO.SERQ. Open does not talk to FujiNet:
; it sets the channel up and marks it OPENING. The physical layer fills and empties the queues
; and does the FujiNet open and close:
;   phase 1  a helper job (fnsrv), FujiBus over ser2 - a driver may not make I/O traps itself
;   phase 2  a scheduler loop task talking to the ROM port hardware (planned)
; Close only marks the channel CLOSING: the physical layer sends what is still queued, closes the
; FujiNet connection and releases the channel block (Technical Guide 6.4.2). Until then the unit
; is in use (ERR.IU).
;
; The code is position independent (no absolute addresses): it can run from RESPR memory or a ROM.

; ---- system
MT_INF      equ $00             ; TRAP #1: A0 = system variables
MT_LIOD     equ $20             ; TRAP #1: link a device driver, A0 = its link ($18 in the block)
MT_LPOLL    equ $1c             ; TRAP #1: link a 50/60 Hz poll task, A0 = its link ($08 in the block)
MM_ALCHP    equ $c0             ; vector: allocate common heap, D1 = size -> A0 (cleared)
IO_QSET     equ $dc             ; vector: set up a queue, A2 = queue, D1 = length
IO_QEOF     equ $e4             ; vector: put EOF into queue A2
IO_SERQ     equ $e8             ; vector: serial I/O on CH_QIN/CH_QOUT
ERR_NF      equ -7
ERR_IU      equ -9
ERR_OM      equ -3

; ---- the driver definition block (DD_), offsets from A3
DD_IO       equ $1c             ; address of the I/O routine
DD_OPEN     equ $20
DD_CLOSE    equ $24
DD_MAGIC    equ $28             ; 'FNQL': how the physical layer finds this block
DD_VERSION  equ $2c             ; word
DD_SLOTS    equ $30             ; 8 longs: channel block of unit 1-8, 0 = free
DD_TICKS    equ $50             ; long: counts the 50/60 Hz poll interrupts (a frame clock for programs)
DD_FLAGS    equ $54             ; byte: bit 0 = the ROM's scheduler task is the physical layer (no fnsrv)
DD_LEN      equ $56

; ---- the channel definition block (CH_), offsets from its base
CH_QIN      equ $18
CH_QOUT     equ $1c
CH_UNIT     equ $20             ; byte 1-8
CH_STATE    equ $21             ; byte, ST_ below
CH_MODE     equ $22             ; byte: FujiNet open mode (aux1)
CH_NETOPEN  equ $23             ; byte: set by the physical layer once FujiNet's open succeeded
CH_URLLEN   equ $24             ; word
CH_URL      equ $26             ; the devicespec, "N1:TCP://..." (URLMAX bytes)
URLMAX      equ 256
QINLEN      equ 2048            ; bytes in the input queue: room for big NET READs
QLEN        equ 512             ; bytes in the output queue
CH_INQ      equ CH_URL+URLMAX   ; $126
CH_OUTQ     equ CH_INQ+$10+QINLEN+2
CH_LEN      equ CH_OUTQ+$10+QLEN+2

ST_OPENING  equ 1               ; open requested, physical layer not done yet
ST_OPEN     equ 2
ST_EOF      equ 3               ; the connection ended: EOF is in the input queue
ST_FAILED   equ 4               ; FujiNet refused the open: EOF is in the input queue
ST_CLOSING  equ 5               ; closed by QDOS, physical layer has to finish and release it

            ifnd    FNROM
            org 0

; ---- CALL entry: link the driver (user mode, from SuperBASIC; must keep A6, return D0)
init:       movem.l d1-d3/a0-a3,-(a7)
            lea     ddb(pc),a3
            bsr     setup
            movem.l (a7)+,d1-d3/a0-a3
            moveq   #0,d0
            rts
            endif

; ---- fill in the driver definition block at A3 and link it (I/O driver + poll task).
; Smashes D0-D3/A0-A3. The ROM (ql/fnrom.asm) calls it with a block from the common heap.
setup:      lea     io(pc),a0
            move.l  a0,DD_IO(a3)
            lea     open(pc),a0
            move.l  a0,DD_OPEN(a3)
            lea     close(pc),a0
            move.l  a0,DD_CLOSE(a3)
            lea     poll(pc),a0
            move.l  a0,$0c(a3)
            move.l  #'FNQL',DD_MAGIC(a3)
            move.w  #3,DD_VERSION(a3)
            clr.l   DD_TICKS(a3)
            clr.w   DD_FLAGS(a3)
            lea     DD_SLOTS(a3),a0
            moveq   #7,d0
.clr:       clr.l   (a0)+
            dbra    d0,.clr
            lea     $18(a3),a0          ; the I/O driver link
            moveq   #MT_LIOD,d0
            trap    #1
            lea     $08(a3),a0          ; the poll task link
            moveq   #MT_LPOLL,d0
            trap    #1
            rts

; ---- open: A0 = name (word length + characters), D3 = access code, A3 = ddb, A6 = system variables
; Every open in the system passes through here first: a name that is not ours must leave all
; registers as they were (the IOSS goes on to the next driver with them).
open:       move.w  (a0),d0             ; length
            cmp.w   #4,d0               ; "n1_" and at least one character
            blt     .notme
            move.b  2(a0),d0
            or.b    #$20,d0
            cmp.b   #'n',d0
            bne     .notme
            move.b  4(a0),d0
            cmp.b   #'_',d0
            bne     .notme
            move.b  3(a0),d0
            sub.b   #'1',d0             ; unit - 1
            cmp.b   #7,d0
            bhi     .notme
            ; ours from here on
            move.w  (a0)+,d1            ; length
            moveq   #0,d2
            move.b  d0,d2
            lsl.w   #2,d2
            tst.l   DD_SLOTS(a3,d2.w)
            bne     .inuse
            move.l  a0,a4               ; name
            move.w  d1,d4               ; its length
            move.w  d2,d5               ; slot offset
            move.b  d3,d7               ; access code (MM.ALCHP smashes D2/D3)
            move.l  a3,-(a7)
            move.l  #CH_LEN,d1
            move.w  MM_ALCHP,a2
            jsr     (a2)                ; -> A0 = channel block (cleared)
            move.l  (a7)+,a3
            tst.l   d0
            bne     .done

            ; the queues
            move.l  a3,-(a7)
            lea     CH_INQ(a0),a2
            move.l  a2,CH_QIN(a0)
            move.l  #QINLEN,d1
            move.w  IO_QSET,a1
            jsr     (a1)
            lea     CH_OUTQ(a0),a2
            move.l  a2,CH_QOUT(a0)
            move.l  #QLEN,d1
            move.w  IO_QSET,a1
            jsr     (a1)
            move.l  (a7)+,a3

            ; unit, mode
            move.w  d5,d0
            lsr.w   #2,d0
            addq.b  #1,d0
            move.b  d0,CH_UNIT(a0)
            moveq   #12,d0              ; OPEN: read/write
            cmp.b   #1,d7
            bne     .notin
            moveq   #4,d0               ; OPEN_IN: read
.notin:     cmp.b   #2,d7
            blo     .mode
            moveq   #8,d0               ; OPEN_NEW, OPEN_OVER: write
.mode:      move.b  d0,CH_MODE(a0)

            ; the devicespec: "N" unit ":" then the rest of the name, scheme upper case up to ':'
            lea     CH_URL(a0),a1
            move.b  #'N',(a1)+
            move.b  CH_UNIT(a0),d0
            add.b   #'0',d0
            move.b  d0,(a1)+
            move.b  #':',(a1)+
            lea     3(a4),a2            ; after "n1_"
            subq.w  #3,d4
            cmp.w   #URLMAX-4,d4
            bls     .lenok
            move.w  #URLMAX-4,d4
.lenok:     move.w  d4,d1
            addq.w  #3,d1
            move.w  d1,CH_URLLEN(a0)
            moveq   #1,d6               ; 1 = still in the scheme
            bra     .copyin
.copy:      move.b  (a2)+,d0
            tst.b   d6
            beq     .put
            cmp.b   #':',d0
            bne     .upper
            moveq   #0,d6
            bra     .put
.upper:     cmp.b   #'a',d0
            blo     .put
            cmp.b   #'z',d0
            bhi     .put
            sub.b   #$20,d0
.put:       move.b  d0,(a1)+
.copyin:    dbra    d4,.copy
            clr.b   (a1)                ; FujiNet wants a 0 at the end

            move.b  #ST_OPENING,CH_STATE(a0)
            move.l  a0,DD_SLOTS(a3,d5.w)
            moveq   #0,d0
.done:      rts
.notme:     moveq   #ERR_NF,d0
            rts
.inuse:     moveq   #ERR_IU,d0
            rts

; ---- close: A0 = channel block. The physical layer finishes it (see the top).
close:      move.b  #ST_CLOSING,CH_STATE(a0)
            moveq   #0,d0
            rts

; ---- poll task, every frame (A3 = ddb): the frame clock
poll:       addq.l  #1,DD_TICKS(a3)
            rts

; ---- I/O: standard IOSS registers, A0 = channel block
io:         cmp.b   #ST_FAILED,CH_STATE(a0)
            beq     .failed
            move.w  IO_SERQ,a4
            jmp     (a4)
.failed:    moveq   #ERR_NF,d0          ; FujiNet refused the open: "not found"
            rts

            ifnd    FNROM
            cnop    0,4
ddb:        ds.b    DD_LEN              ; the driver definition block (inside the RESPR area)
            endif

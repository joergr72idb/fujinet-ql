# Phase 2: FujiNet on the QL's ROM port - design (draft, 2026-12-05)

The phase 1 driver (`ql/fndrv.asm`) and the FujiBus code (`ql/fujibus.c`) stay as they are. Phase 2
replaces their transport: instead of ser2 (9600 baud, reception through the 8049 IPC), FujiBus bytes go
through the ROM cartridge port J2. The board on J2 is the fujiversal pattern from
[fujinet-cpc](https://github.com/joergr72idb/fujinet-cpc): an RP2350B on the bus and an ESP32-S3 running
FujiNet, joined by USB. The ROM on the board carries the driver, so a plain QL needs no `LBYTES`.

**Target: a pure QL** - no Gold Card, no RAM or other expansion, nothing else in the ROM slot (decided
2026-12-05: the friend's machine). Designs for expanded QLs are out of scope.

Sources are marked: **[SM]** QL Service Manual (Sinclair Research), **[TG]** QL Technical Guide (Tebby,
Karlin), both in the private reference library (`reference/ql/`); **[QL-SD]** the QL-SD manual and QL forum
posts (links at the end). **[verify]** = not in our sources, to measure on a real QL.

## 1. What J2 offers

J2 is a 30-way edge connector, rows a and b, 1-15 [SM, table 5.5 "J2 30-way Edge connector"; pinout from
the "SIDE CONNECTORS" table in Figure 1.5, Issue 6 circuit diagram, PDF p. 75; the wire labels at the J2
symbol, PDF p. 74, agree pin for pin]:

| Pin | a | b |
|---|---|---|
| 1 | - (not connected) | VDD (+5 V) |
| 2 | A12 | A14 |
| 3 | A7 | A13 |
| 4 | A6 | A8 |
| 5 | A5 | A9 |
| 6 | **key slot** | **key slot** |
| 7 | A4 | A11 |
| 8 | A3 | ROMOEH |
| 9 | A2 | A10 |
| 10 | A1 | A15 |
| 11 | A0 | D7 |
| 12 | D0 | D6 |
| 13 | D1 | D5 |
| 14 | D2 | D4 |
| 15 | GND | D3 |

What is **not** there: no R/W, no DSL/ASL, no DTACKL, no clock, no reset, no interrupt, no A16-A19.
The port can only be read, and the board cannot stretch a cycle.

- **ROMOEH** (active high) comes from the ZX8301, which decodes A16/A17: "When ROM is being addressed
  both are in the low state" [SM 1.x, CPU section]. On Issue 6 boards the internal ROMs are "enabled
  directly by the signal ROMOEH from ZX8301" [SM, Read Only Memory]. So ROMOEH is high for every ROM
  access in $00000-$0FFFF; the cartridge itself decodes A15 = A14 = 1.
- **Window:** $0C000-$0FFFF, 16K [TG memory map: "Plug-in ROM cartridge (16 kbytes)" at $0C000]. The
  Service Manual's "32k bytes of memory (addresses C000-FFFF)" contradicts its own address range; the
  range wins. The 48K system ROM is 0-$BFFF [SM: 32K + 16K ROM, IC33/IC34].
- **ROM header:** $4AFB0001 at the base, then relative pointers to the BASIC procedure list and the init
  routine, then a description string; init runs in user mode, must keep A6 and restore A0/A3, max 128
  bytes of stack; all code position independent [TG 11.4]. The kit's `samples/romhello.asm` already does
  this in sQLux.
- **Writes:** none on this port. Data from the QL to the board travels in the **address** of a read, as
  QL-SD does it: "a write of one single byte ... is initiated by a read access to a specific register
  bank offset by the value of the byte to be written" [QL-SD manual].

## 2. Register map (the 16K window)

| Address | Read gives | Side effect |
|---|---|---|
| $C000-$FDFF | the driver ROM (15.5K) | - |
| $FE00+b ($FE00-$FEFF) | STATUS (below) | byte **b** goes to FujiNet (TX FIFO) |
| $FF00 | the next byte from FujiNet (RX FIFO head) | pops it - only if RXA was set |
| $FF01 | STATUS | - |
| $FF02 | RX count, low byte | - |
| $FF03 | RX count, high byte | - |
| $FF04-$FF05 | `'F' 'N'`: the board is there | - |
| $FF06 | interface version (1) | - |
| $FF0F | STATUS | clears both FIFOs (resync) |
| other $FFxx | $00 | reserved |

STATUS: bit 0 RXA (a byte waits in $FF00), bit 1 TXF (TX FIFO full: do not send), bit 6 LINK (the ESP32
side is up), bit 7 always 1.

The stream through $FE00/$FF00 is exactly the byte stream that phase 1 sends over ser2: SLIP-framed
FujiBus packets. The board does not look into it; on the FujiNet side it arrives like a serial line
(BUILD_RS232 over USB, as on fujinet-cpc). So `ql/fujibus.c` only gets a second transport:

```c
/* send */   while (*(volatile u8 *)0xFF01 & 2) ;  (void)*(volatile u8 *)(0xFE00 + byte);
/* receive */ if (*(volatile u8 *)0xFF01 & 1) byte = *(volatile u8 *)0xFF00;
```

One read per byte: ~2-3 us per byte in a 68008 loop [verify], i.e. well over 100 KB/s against
phase 1's 960 B/s.

**Read side effects are dangerous by nature:** anything that reads $FExx or $FF00 (a memory monitor, a
ROM checksum, a careless PEEK loop) sends or swallows bytes. That is why both sit at the top, away from the
ROM, and why $FF00 pops only when RXA was set (a stray read of an empty FIFO changes nothing). The
68008 has no data prefetch, and code never runs in the register area, so the driver itself reads each
address exactly once.

Not used: QL-SD's map ($C800-$FEE0 ROM, $FEE0-$FFFF registers) - both cards need the same slot anyway.

## 3. The board

```
 QL J2 (5 V) ----------------------------------------------------- board (3.3 V logic)
  A0-A15  -->  2 x 74LVC245A (DIR fixed, QL -> RP)  -->  GPIO 0-15
  ROMOEH  -->  74LVC1G10 NAND3 (ROMOEH, A15, A14) = /SEL  -->  GPIO 24, and /OE of the data '245
  D0-D7   <--  74LVC245A (DIR fixed, RP -> QL), /OE = /SEL  <--  GPIO 16-23
                                     RP2350B  --USB (CDC)--  ESP32-S3 (FujiNet, BUILD_RS232)
```

- **Level shifters on every signal**, as on fujinet-cpc: 74LVC at 3.3 V take 5 V inputs (5.5 V
  tolerant), their 3.3 V outputs are TTL highs for the QL (VIH 2.0 V) [verify: 68008 / ZX8301 input
  levels], and Ioff keeps them off the bus when the board is unpowered.
- **The data bus is output only.** There are no writes, so its '245 never turns around - simpler than the
  CPC's gated DIR/OE logic. Its /OE comes straight from the NAND3, i.e. from the QL's own signals: the
  board drives D0-D7 exactly while ROMOEH is high and the address is in $C000-$FFFF, whatever the RP2350
  is doing. That is the lesson of the CPC's ROMDIS (fujinet-cpc `docs/hardware.md`: decided in logic,
  not by the firmware). If the board is unpowered or the RP has not started, the '245 drives whatever
  its inputs float to - **a pull-down / firmware-ready gate on the NAND (4th input: READY from the RP,
  10k pull-down) keeps the board off the bus until the firmware runs.** -> 74LVC1G21 AND4 + inverter,
  or a 74LVC1G10 + 74LVC1G08 [to decide in the schematic].
- **GPIO map (RP2350B):** 0-15 A0-A15, 16-23 D0-D7, 24 /SEL, 25 ROMOEH (raw, for the logic analyser
  and diagnostics), 26 READY (out), free from 27 on. A0-A15 + /SEL in one run: one PIO `in pins, 25`.
- **Power:** the QL's +5 V (J2 b1) comes from its 7805, which already runs hot; an ESP32-S3 with Wi-Fi
  draws peaks of several hundred mA. Proposal: the board has its own USB-C 5 V; J2's VDD is not used for
  the S3 [verify: what QL-SD and other J2 cards draw from VDD].
- **Mechanics:** a 30-way 0.1" edge card, key at position 6 (both rows) [SM]. The real QL's cartridge
  slot is at the back; the card sticks out like a ROM cartridge.

## 4. Timing [verify - nothing here is measured yet]

The 68008 runs at 7.5 MHz from the ZX8301 (CLKCPU) [SM]: one clock = 133 ns, a bus cycle without wait
states = 4 clocks = 533 ns. The ROM cartridge has no DTACK, so the ZX8301 terminates the cycle on its own
schedule, as for the internal ROMs (23128 mask ROMs / EPROMs, typically 250 ns parts [SM parts list,
speed grade not given]). Estimate: the data must be on D0-D7 about **250-300 ns after the address /
ROMOEH**, held until the end of the cycle.

How the RP2350 makes that, faster than the CPC's core1 polling loop (159-215 ns at 250 MHz there):

- The **whole 16K window is a RAM table** in the RP2350 (ROM image + register bytes).
- **PIO + DMA serve every read**, the usual Pico ROM-emulator technique: a PIO state machine samples
  A0-A15 when /SEL falls and pushes the address; a DMA channel uses it as the low bits of a pointer into
  the 16K-aligned table; a second DMA puts that byte into a PIO TX FIFO, which drives D0-D7. No CPU in the
  path: roughly 50-100 ns [verify: count on the breadboard].
- A second state machine reports each finished register access (rising /SEL with A15-A8 = $FE or $FF) to
  **core1**, which does the side effects: TX byte into the USB FIFO, RX pop, and rewrites the table bytes
  $FF00-$FF03 (next RX byte, STATUS, count) before the next access. The 68008 cannot read the same
  register again in under ~1 us (one instruction), which leaves core1 hundreds of cycles.

To measure on the real QL with the logic analyser (Pico 2 + LogicAnalyzer, through a 74LVC245A probe
buffer as in fujinet-cpc `docs/bringup.md`): ROMOEH vs A15/A14, the earliest and latest sampling point
(DSL rising, from J1), and whether **ROMOEH is ever high during a write cycle** into $0C000-$0FFFF (RDWL on
J1). If it were, the board would drive against the CPU: then RDWL from J1 or a 4th NAND input is needed.

## 5. Software on the QL

**Mirrors on a pure QL.** An unexpanded QL "does not look at address lines A18 and A19" [TG 11.2], so
$40000-$FFFFF repeat $00000-$3FFFF. Two consequences:

- At boot QDOS looks for ROM headers in the cartridge slot *and* in the eight peripheral slots
  $C0000-$DC000 [TG 11.3, 11.4]. Slot $CC000 is a mirror of $0C000: it shows **our header a second time**
  [verify in sQLux and on the real QL]. The init routine therefore links the driver only if no 'FNQL'
  block is in the driver list yet (the same search `network.c` and `fnsrv` do), and its BASIC procedures
  must tolerate being linked twice (or the init skips them from the mirror: A3 = ROM base, $CC000 vs
  $0C000).
- Any read of a mirrored register ($4FE00+b, $8FF00, ...) acts on the board. Nothing on a pure QL reads
  there in normal running; the boot RAM test probes above $40000 [verify: which addresses]. The design
  tolerates it: the RX pop only happens when RXA was set (empty at boot), stray TX bytes are garbage
  before the first SLIP END, which FujiNet's framing drops, and the driver's init reads $FF0F (clear both
  FIFOs) before its first packet.

1. **The board's ROM** ($C000): header, BASIC keywords (done 2026-12-05: `FN_INFO [#ch]`, `FN_GET url$
   [,file$] [,seconds]`, the function `FN_LINK`; later `FN_MOUNT` etc.), and the init
   routine, which links `fndrv` straight from the ROM (it is already position independent) and starts
   the physical layer. No `LBYTES`, no `CALL`.
2. **Physical layer, step a:** `fnsrv` as it is, with `fujibus.c` on the port transport above, EXEC'd from
   win1_ or started by the ROM. Proves the board with the code that works today.
3. **Physical layer, step b - done 2026-12-05:** a scheduler loop task in the ROM (`ql/fnrom.asm`,
   MT.LSCHD) instead of the job: the same states as `fnsrv` (OPENING/OPEN/CLOSING). One FujiBus
   transaction at a time; a pass sends up to 4 requests and polls ~5 ms for each reply, a late reply is
   collected on later passes (10 s timeout). 64 bytes of stack, A3 changed by the queue vectors - the
   block lives in A4, the port base in A5. The ROM sets bit 0 of DD_FLAGS; `fnsrv` then refuses to start.
   The whole interface is in the ROM now (2.8K with the keywords): plug in, boot, `OPEN #3,"n1_tcp://..."`.
4. **Later:** FujiNet's disks as a QDOS directory device (`FN1_`?), CONFIG for the QL.

## 6. Emulator first

Before any board: **an sQLux model of the board**, as fujinet-cpc's CPCSE patch.

**Status 2026-12-05: works.** `emulator/sqlux-fujinet-rom.patch` (`fnrom.c`: the registers of section 2,
the byte stream on a host serial device, `FUJINET = <device>` in sqlux.ini), built by `tools/sqlux.sh
build` from the QL kit's sQLux source. `ql/fnrom.asm` is the board's ROM (2.8K): it links `fndrv`
at boot with its block in the common heap. `fujibus.c -DFB_ROMPORT` gives `fntestp` and `fnsrvp`.
`make test-rom` (PHASE 1 OK, the same 164/133 bytes as over ser2) and `make test-rom-driver` (echo and
HTTP from SuperBASIC, no LBYTES) and `make test-rom-basic` (the keywords) pass; Quest of the Four's QL client plays over it (`make shot LINE=rom`
there). The A18/A19 mirrors are not modelled (sQLux maps RAM up to RAMTOP, nothing repeats).

Speed, emulated at real QL speed (SPEED = 1), the Quest of the Four map (4 KB):

| Physical layer | Map |
|---|---|
| phase 1: `fnsrv`, ser2 at 9600 baud | ~7 s |
| `fnsrvp` (C job) through the port, 512-byte queues | ~3.5 s |
| ROM scheduler task, 512-byte input queue | ~2 s (136-byte READs: the queue was the limit) |
| ROM scheduler task, **2K input queue** | **~1.3 s** (512-byte READs; the rest is the client's own work) |

Two bugs found on the way, both now fixed: IO.QTEST reports the free space in D2 only when the queue holds
bytes (an empty queue returns ERR.NC and leaves D2 alone - `fnq.s` had it too, by luck harmless); and a
helper that clobbered the register the STATUS count was in.

C68 note: `(void)*(volatile u8 *)a` is dropped by the compiler - a register read for its side effect
must store the value (`fb_rp_sink`).

- A patch to sQLux's memory read path for $0C000-$0FFFF: the ROM image (the ROMPORT file, as today) plus
  the registers of section 2; the byte stream goes to a host serial device - the same pty cable and
  FujiNet-PC RS232 setup as phase 1 (`tools/ptybridge.py`, `tools/fujinet-pc.sh`).
- `make test-rom`: the QL boots with the ROM in the port, the driver links itself, the phase 1 tests and
  Quest of the Four run over it.
- What it proves: the register interface, the ROM, the driver. Not the timing - that is the breadboard's
  job (section 4).

## 7. Open questions

- ROMOEH during writes (section 4) - decides whether the board needs RDWL from J1.
- The friend's QL: board issue (pre-Issue 6 boards select the ROMs through links JU1-JU6 and IC17 [SM] -
  does ROMOEH reach J2 the same way?) and ROM version (JM/JS/Minerva): the ROM and driver must run on the
  plain Sinclair ROMs, not only on Minerva (the emulator's ROM).
- The mirrors (section 5): does the boot scan really find the header at $CC000, and what does the boot
  RAM test read above $40000.
- 5 V current from J2 VDD (section 3).
- If ROMOEH turns out to be high during writes: on a pure QL the expansion connector J1 is free, so
  RDWL could come from there - but that means a second connector; avoid if the measurement allows.

## Sources

- QL Service Manual, Sinclair Research: J2 pinout (Fig. 1.5 side connectors, PDF p. 75; J2 symbol p. 74),
  table 5.5, ROM/ZX8301 description (section 1).
- QL Technical Guide, Tebby/Karlin: memory map, sections 11.2-11.4 (CPU interface, ROM header).
- [QL-SD user manual, register write through reads](https://manualshive.com/en/manual/sinclair/ql-sd/1280297?page=24)
- [QL forum: ROM cartridge port pinout](https://theqlforum.com/viewtopic.php?p=2633),
  [writes as reads, partial decoding](https://www.qlforum.co.uk/viewtopic.php?p=46780)

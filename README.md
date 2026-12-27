# FujiNet for the Sinclair QL

> **Made with AI:** most of this project was built together with Claude, Anthropic's AI assistant:
> much of the code, the documentation and the texts. The idea, the testing and the decisions about
> what goes in are mine. If you'd rather not spend your time on AI-assisted work, that's completely
> fine - thanks for stopping by!

> **Not an official FujiNet project.** This is a private experiment, not made or endorsed by the FujiNet
> team: a try to use the same network code on the Sinclair QL as on the machines that have a FujiNet, for
> example in [Quest of the Four](https://github.com/joergr72idb/quest-of-the-four), where all clients
> share one C core. The official project is [fujinet.online](https://fujinet.online/).

> **Status: works in the emulator only.** The driver, the ROM and the SuperBASIC keywords run in sQLux
> against FujiNet-PC. No board exists yet, and nothing here has run on a real QL.

A FujiNet interface for the Sinclair QL, built emulator first - the same path as
fujinet-cpc (FujiNet for the Amstrad CPC, not public yet): the QL talks FujiBus (SLIP-framed
packets, fujinet-firmware's RS232 bus) to FujiNet-PC, later to a real FujiNet.

The plan and the reasons behind it: [docs/plan.md](docs/plan.md) (the QL kit's
`docs/fujinet-plan.md`, continued here).

## Phase 1: FujiBus over SER2

```
 sQLux (QL)                 tools/ptybridge.py            FujiNet-PC (RS232)        tools/test_servers.py
 ql/fntest + ql/fujibus  -> ser2 = build/pty/ql  ====  build/pty/fujinet  ->  N: TCP/HTTP  ->  echo :6801, http :6802
```

- `ql/fujibus.c` - FujiBus in C68 over a QDOS serial channel (`ser2ir`: ser2, no handshake, raw).
  A port of fujinet-cpc's `cpc/fujibus.c`: the packet code is the same, the transport is IO.SSTRG /
  IO.FBYTE with timeouts in frames.
- `ql/fntest.c` - the test: N: TCP to an echo server (write, read back), N: HTTP GET of a file;
  ends with `PHASE 1 OK`.
- `tools/ptybridge.py` - the virtual serial cable: two pty pairs, bytes copied between them, every
  chunk logged with its direction (`build/logs/line.log`).
- `tools/fujinet-pc.sh` - fujinet-firmware (unmodified) built as RS232, run on a serial device.

```sh
tools/fujinet-pc.sh build     # once, ~15 min (build/fujinet-pc)
make test                     # everything automatic -> build/shot.png, build/logs/line.log
```

Needs the [QL kit](https://github.com/joergr72idb/development-kit-ql-and-fujinet) next to this
folder (`DEV=` for another place), set up with its `tools/setup-linux.sh`.

**Status 2026-12-05: PHASE 1 OK** (first run, ~30 s): the QL opened N:TCP and N:HTTP through FujiNet-PC,
the echo and the file came back; 9 request/reply pairs, 164 bytes out, 133 in (`build/logs/line.log`).
The QDOS device driver works too (below).

**What phase 1 proves:** the FujiBus code and the driver logic on the QL. **Not** the serial speed:
sQLux connects ser2 straight to the host, while a real QL receives through the 8049 IPC, which loses
characters at higher baud rates. That is why the real interface is planned for the ROM port.

## Phase 2: the ROM port (design)

The real interface goes on the ROM cartridge port J2: an RP2350B + ESP32-S3 board whose ROM carries the
driver, bytes to FujiNet sent as reads of `$FE00+byte` (the port has no write line), received from `$FF00`.
Design, J2 pinout and open questions: [docs/romport.md](docs/romport.md).

**The board as an sQLux model works (2026-12-05):** `ql/fnrom.s` is the board's ROM (2.8K): it links the
driver at boot *and* is the physical layer (a scheduler loop task) - no job, no LBYTES: boot and `OPEN`.
`emulator/sqlux-fujinet-rom.patch` is the board (registers $FE00-$FFFF, bytes to FujiNet-PC). The Quest of
the Four map loads in ~1.3 s instead of ~7 s over ser2.

```sh
tools/sqlux.sh build          # once: the kit's sQLux + the board patch -> build/sqlux-build/sqlux
make test-rom                 # PHASE 1 OK through the ROM port (fntestp)
make test-rom-driver          # n1_/n2_ from SuperBASIC - no LBYTES, the ROM linked the driver
make test-rom-basic           # the ROM's SuperBASIC keywords (below); FN_GET's file checked byte for byte
RAMTOP=256 WIN_SIZE=2x make run-rom   # the board in a window (128K QL, FujiNet-PC, test servers): try them
```

The ROM also brings SuperBASIC keywords:

```basic
FN_INFO                                             : REMark ROM, board, link, every unit in use
FN_GET "http://127.0.0.1:6802/hello.txt"            : REMark download to #1 (first free unit)
FN_GET "n3_http://host/file.txt","win1_file_txt"    : REMark ... or to a file: "9800 bytes"
FN_GET "n1_tcp://host:port/",f$,10                  : REMark give up after 10 s without data
PRINT FN_LINK                                       : REMark 1 = the board has a link to FujiNet
```

`FN_GET url$ [,file$] [,seconds]`: the download stops with "not complete" when nothing came for `seconds`
(default 30, 0 = wait for ever, at most 600); what came stays in the file.

`FN_INFO #2` prints to another channel. A URL FujiNet cannot fetch (HTTP 404, TCP refused) gives
"not found", for `FN_GET` and `OPEN`/`OPEN_IN` alike: an error in FujiNet's first STATUS, before any data,
fails the open.

## The device driver: `n1_` - `n8_` from SuperBASIC

```basic
a=RESPR(2048): LBYTES win1_fndrv_bin,a: CALL a      : REMark link the driver (no Toolkit II needed)
EXEC win1_fnsrv                                     : REMark phase 1 physical layer (ser2)
OPEN #3,"n1_tcp://127.0.0.1:6801/": PRINT #3,"HELLO VIA N1_": INPUT #3,a$: PRINT a$: CLOSE #3
OPEN_IN #4,"n2_http://127.0.0.1:6802/hello.txt": INPUT #4,b$: PRINT b$: CLOSE #4
```

`n<unit>_<url>`: unit 1-8 is FujiNet's N1:-N8:, the rest is the URL (sent as `N1:TCP://...`, scheme in upper
case). `OPEN` opens read/write (12), `OPEN_IN` read only (4, HTTP GET), `OPEN_NEW`/`OPEN_OVER` write (8).
Every serial I/O call works on the channel (PRINT, INPUT, INKEY$, ...); the end of the connection is end of
file. If FujiNet refuses the open, the first I/O reports "not found".

Split along the lines of the QL Technical Guide (section 6):

- `ql/fndrv.s` (GNU as, 510 bytes, position independent) - the **access layer**: open/close/I/O for
  `n1_`-`n8_`. Each channel has an input and an output queue; the system routine IO.SERQ serves all serial
  I/O from them. Open and close only mark the channel; a driver may not make I/O traps itself (2.2.3).
  A poll task counts the 50 Hz interrupts (long at $50 in the definition block): a frame clock for programs.
- `ql/fnsrv.c` + `ql/fnq.s` (C68) - the **physical layer for phase 1**: a job that does the FujiNet open,
  moves the queues through FujiBus over ser2 (NET WRITE, STATUS, READ), puts EOF in when the connection
  ends, and finishes the close (sends the rest, NET CLOSE, releases the channel block). Queue operations
  in supervisor mode, so they are atomic against the driver.
- Phase 2 keeps `fndrv` as it is and replaces the job with a scheduler loop task that talks to the ROM port.

`make test-driver` runs exactly the lines above in the emulator (step screenshots `build/shot-*.png`).
Tested 2026-12-05: echo and HTTP GET both come back in SuperBASIC.

## Ports (127.0.0.1)

8011 FujiNet-PC web interface (fujinet-cpc's uses 8010), 6801 echo, 6802 HTTP.

## Build your own reference library

The manuals of the time - programmer's references, technical guides, ROM listings, the
datasheets of the chips - are the best source for registers, addresses, timings and ROM or
operating system calls: better than memory, and much better than an AI's guess. This repository
cannot ship them, because most are still under copyright. **Everyone has to build their own
library.** Many Sinclair QL books and manuals are scanned on the Internet Archive
([archive.org](https://archive.org)); check the rights for each one before you download it.

Keep the PDFs next to the repositories, outside git, for example `../reference/<machine>/`, with a
text version of each (OCR, e.g. `ocrmypdf` and `pdftotext`) so that `grep` finds a register in
seconds. This repository's `CLAUDE.md` tells an AI agent to search that folder before it states a
hardware fact, and to name book and page; without the folder it says so instead of guessing.

## Licence

GPL-3.0 (like FujiNet; `ql/fujibus.c` is derived from fujinet-cpc's GPL-3 code).

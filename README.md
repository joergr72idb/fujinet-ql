# FujiNet for the Sinclair QL

A FujiNet interface for the Sinclair QL, built emulator first - the same path as
[fujinet-cpc](https://github.com/joergr72idb/fujinet-cpc): the QL talks FujiBus (SLIP-framed
packets, fujinet-firmware's RS232 bus) to FujiNet-PC, later to a real FujiNet.

The plan and the reasons behind it: [docs/plan.md](docs/plan.md) (the QL kit's
`docs/fujinet-plan.md`, continued here).

**Vibe coded:** generated with [Claude Code](https://claude.com/claude-code) from prompts; every
commit carries a `Co-Authored-By: Claude` line.

## Phase 1: FujiBus over SER2 (now)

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
Next: the same as a QDOS device driver (`OPEN #3,"n1_..."` from SuperBASIC), see docs/plan.md.

**What phase 1 proves:** the FujiBus code and the driver logic on the QL. **Not** the serial speed:
sQLux connects ser2 straight to the host, while a real QL receives through the 8049 IPC, which loses
characters at higher baud rates. That is why the real interface is planned for the ROM port.

## Ports (127.0.0.1)

8011 FujiNet-PC web interface (fujinet-cpc's uses 8010), 6801 echo, 6802 HTTP.

## Licence

GPL-3.0 (like FujiNet; `ql/fujibus.c` is derived from fujinet-cpc's GPL-3 code).

# CLAUDE.md - fujinet-ql

Notes for Claude Code working on this repo. Sources in the docs are marked as in docs/romport.md:
[TG] QL Technical Guide, [SM] QL Service Manual (both in the private library below).

## Reference library (local, never in git)

- Before stating registers, addresses, timings or ROM/BIOS/OS calls, search the private reference
  library first: `cd ../reference && _tools/find.sh PATTERN ql` (QL Technical Guide, Service Manual and more; fujinet for the FujiNet manuals). Name the source with book
  and PDF page (e.g. "Programmierlexikon für den Atari ST p.90"). The text is OCR: check hex values
  and tables on the PDF page itself. If the library is missing (another computer) or has nothing,
  say so instead of guessing.

## Assembler (since 2026-12-23)

- `ql/fndrv.s` and `ql/fnrom.s` are GNU as syntax (`m68k-linux-gnu-as`, apt `binutils-m68k-linux-gnu`;
  `M68K_AS`/`M68K_OBJCOPY`), like the QL kit since v1.1. vasm is gone (its GitHub mirror was emptied, the
  author emails the source only) - don't look for other mirrors. Translated by `tools/vasm2gas.py`;
  `tools/equivcheck.py OLD NEW` showed the binaries equal to vasm's except CMPI-vs-CMP-style encodings of
  `#imm,Dn` (same length, same flags). Branches without a size are written as GNU's relaxing `jra`, `jbsr`,
  `jne`, ... (plain `bra`/`bsr` stay 16-bit in GNU as). `lea n(An),An` (n 1-8) is written as `addq.l` (vasm
  did that itself). The ROM size check (< $3E00) is in the Makefile: GNU as cannot test `.` in `.if`.

# CLAUDE.md - fujinet-ql

Notes for Claude Code working on this repo. Sources in the docs are marked as in docs/romport.md:
[TG] QL Technical Guide, [SM] QL Service Manual (both in the private library below).

## Reference library (local, never in git)

- Before stating registers, addresses, timings or ROM/BIOS/OS calls, search the private reference
  library first: `cd ../reference && _tools/find.sh PATTERN ql` (QL Technical Guide, Service Manual and more; fujinet for the FujiNet manuals). Name the source with book
  and PDF page (e.g. "Programmierlexikon für den Atari ST p.90"). The text is OCR: check hex values
  and tables on the PDF page itself. If the library is missing (another computer) or has nothing,
  say so instead of guessing.

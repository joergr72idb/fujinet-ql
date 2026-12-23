#!/usr/bin/env python3
"""equivcheck.py VASM.bin GNU.bin - checks that two 68000 binaries differ only in the encoding of
"immediate to data register" instructions: GNU as writes CMPI/ORI/ANDI/SUBI/ADDI #imm,Dn where vasm
writes CMP/OR/AND/SUB/ADD #imm,Dn. Both forms have the same length and set the flags the same way.
Every differing 16-bit word must be such an opcode pair; everything else must be identical."""
import sys

# GNU's immediate form (bits 15-8) -> the matching vasm form (CMP/OR/AND/SUB/ADD <ea>,Dn)
PAIRS = {0x0C: 0xB000, 0x00: 0x8000, 0x02: 0xC000, 0x04: 0x9000, 0x06: 0xD000}


def vasm_form(g):
    hi, size, mode, reg = g >> 8, (g >> 6) & 3, (g >> 3) & 7, g & 7
    if hi not in PAIRS or size == 3 or mode != 0:     # only data registers (mode 0)
        return None
    return PAIRS[hi] | reg << 9 | size << 6 | 0x3C   # <ea> = #imm (mode 7, reg 4)


a, b = open(sys.argv[1], 'rb').read(), open(sys.argv[2], 'rb').read()
if len(a) != len(b):
    sys.exit(f'different lengths: {len(a)} {len(b)}')
words = 0
for o in range(0, len(a) - 1, 2):
    va, gn = a[o] << 8 | a[o + 1], b[o] << 8 | b[o + 1]
    if va != gn:
        if vasm_form(gn) != va:
            sys.exit(f'offset {o:#06x}: vasm {va:04x}, gnu {gn:04x} - not an equivalent encoding')
        words += 1
if len(a) % 2 and a[-1] != b[-1]:
    sys.exit('the last byte differs')
print(f'{sys.argv[2]}: {len(a)} bytes, identical except {words} equivalent immediate encodings')

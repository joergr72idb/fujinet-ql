#!/usr/bin/env python3
"""vasm2gas.py - translates the 68000 sources of this repo from vasm's Motorola syntax to GNU as
syntax (m68k-linux-gnu-as), for the switch away from vasm (2026-12-23). One-off tool, kept for the
record: the result was checked byte for byte against vasm's output (tools/vasm2gas.py IN OUT).

What it changes: comments ; -> |, $hex -> 0x, %bin -> 0b, 'c' -> numbers, registers -> %d0 %a0 ...,
* (location) -> ., local labels .x -> <last global>.x, NAME equ X -> .equ, dc/ds -> .byte/.word/
.long/.ascii/.space, even/cnop/include/ifnd/if/endif/fail/org -> GNU directives."""
import re
import sys

BRANCH = {'bra': 'jra', 'bsr': 'jbsr'}
BRANCH.update({'b' + c: 'j' + c for c in
               ('hi', 'ls', 'cc', 'cs', 'ne', 'eq', 'vc', 'vs', 'pl', 'mi', 'ge', 'lt', 'gt', 'le')})
BRANCH.update({'bhs': 'jcc', 'blo': 'jcs'})          # GNU as has no jhs/jlo
REG = re.compile(r'(?<![\w.%])(d[0-7]|a[0-7]|sp|pc|sr|ccr|usp)(?![\w])', re.I)


def split_comment(line):
    q = None
    for i, c in enumerate(line):
        if q:
            if c == q:
                q = None
        elif c in '"\'':
            q = c
        elif c == ';':
            return line[:i].rstrip(), line[i + 1:]
    return line.rstrip(), None


def split_args(s):
    out, cur, q, depth = [], '', None, 0
    for c in s:
        if q:
            cur += c
            if c == q:
                q = None
        elif c in '"\'':
            q = c
            cur += c
        elif c == '(':
            depth += 1
            cur += c
        elif c == ')':
            depth -= 1
            cur += c
        elif c == ',' and depth == 0:
            out.append(cur.strip())
            cur = ''
        else:
            cur += c
    if cur.strip():
        out.append(cur.strip())
    return out


class Conv:
    def __init__(self):
        self.glob = None

    def local(self, name):
        return f'{self.glob}{name}' if self.glob else name[1:]

    def expr(self, s):
        """an operand or expression, outside of strings"""
        out, i = '', 0
        while i < len(s):
            c = s[i]
            if c == "'":                                  # character constant(s) -> number
                j = s.index("'", i + 1)
                v = 0
                for ch in s[i + 1:j]:
                    v = v * 256 + ord(ch)
                out += hex(v)
                i = j + 1
                continue
            if c == '"':
                j = s.index('"', i + 1)
                out += s[i:j + 1]
                i = j + 1
                continue
            if c == '$' and i + 1 < len(s) and s[i + 1] in '0123456789abcdefABCDEF':
                j = i + 1
                while j < len(s) and s[j] in '0123456789abcdefABCDEF':
                    j += 1
                out += '0x' + s[i + 1:j]
                i = j
                continue
            if c == '%' and i + 1 < len(s) and s[i + 1] in '01':
                j = i + 1
                while j < len(s) and s[j] in '01':
                    j += 1
                out += '0b' + s[i + 1:j]
                i = j
                continue
            if c == '*':                                  # location or multiplication?
                prev = out.rstrip()[-1:] if out.rstrip() else ''
                if prev == '' or prev in '+-*/(,<>=!&|#~':
                    out += '.'
                else:
                    out += '*'
                i += 1
                continue
            if c == '.' and i + 1 < len(s) and (s[i + 1].isalpha() or s[i + 1] == '_') \
                    and (not out or not (out[-1].isalnum() or out[-1] in '_)')):
                j = i + 1
                while j < len(s) and (s[j].isalnum() or s[j] == '_'):
                    j += 1
                out += self.local(s[i:j])
                i = j
                continue
            m = re.match(r'[A-Za-z_][\w]*', s[i:])
            if m:
                w = m.group(0)
                if REG.fullmatch(w) and not (out.endswith('.') or out.endswith('%')):
                    out += '%' + w.lower()
                else:
                    out += w
                i += len(w)
                continue
            out += c
            i += 1
        return out

    def data(self, size, args):
        lines, nums = [], []
        d = {'b': '.byte', 'w': '.word', 'l': '.long'}[size]
        for a in split_args(args):
            if a.startswith('"'):
                assert size == 'b', a
                if nums:
                    lines.append(f'{d} ' + ', '.join(nums))
                    nums = []
                lines.append(f'.ascii {a}')
            else:
                nums.append(self.expr(a))
        if nums:
            lines.append(f'{d} ' + ', '.join(nums))
        return lines

    def line(self, raw):
        code, comment = split_comment(raw.rstrip('\n'))
        cmt = f'  |{comment}' if comment is not None else ''
        if not code.strip():
            return [f'|{comment}' if comment is not None else '']
        label = None
        rest = code
        if not code[0].isspace():
            m = re.match(r'([.\w]+):?\s*(.*)', code)
            label, rest = m.group(1), m.group(2)
        parts = rest.split(None, 1)
        op = parts[0].lower() if parts else ''
        args = parts[1] if len(parts) > 1 else ''
        if op == 'equ':
            return [f'        .equ {label}, {self.expr(args)}{cmt}']
        out = []
        if label:
            if label.startswith('.'):
                out.append(f'{self.local(label)}:')
            else:
                self.glob = label
                out.append(f'{label}:')
        if not op:
            out[-1] += cmt
            return out
        ind = '        '
        if op in ('dc.b', 'dc.w', 'dc.l', 'dc'):
            body = self.data(op[-1] if '.' in op else 'w', args)
        elif op in ('ds.b', 'ds.w', 'ds.l'):
            n = {'b': 1, 'w': 2, 'l': 4}[op[-1]]
            body = [f'.space {self.expr(args)}' + (f'*{n}' if n > 1 else '')]
        elif op == 'even':
            body = ['.even']
        elif op == 'cnop':
            a = split_args(args)
            assert a[0] == '0', args
            body = [f'.balign {self.expr(a[1])}']
        elif op == 'include':
            body = ['.include ' + args.replace('.asm"', '.s"')]
        elif op in ('ifnd', 'ifd'):
            body = [('.ifndef ' if op == 'ifnd' else '.ifdef ') + args.strip()]
        elif op == 'if' and args.strip().startswith('*'):
            body = ['.if 0  | was: if ' + args.strip() + ' - GNU as cannot test the location here; the Makefile checks the size']
        elif op == 'if':
            body = ['.if ' + self.expr(args)]
        elif op == 'else':
            body = ['.else']
        elif op in ('endif', 'endc'):
            body = ['.endif']
        elif op == 'fail':
            body = ['.error ' + args.strip()]
        elif op == 'org':
            assert self.expr(args).strip() in ('0', '0x0'), args
            body = ['| org 0: GNU as starts the section at 0']
        else:
            # branches without a size: GNU as relaxes only its j forms (jra, jbsr, jne, ...) to the
            # shortest branch, as vasm does with bra/bsr/bne
            if op in BRANCH:
                op = BRANCH[op]
            # vasm's optimisation lea n(An),An -> addq.l #n,An (n = 1..8, flags untouched by both)
            m = re.fullmatch(r'\s*([1-8])\((a[0-7])\),\2\s*', args, re.I)
            if op == 'lea' and m:
                op, args = 'addq.l', f'#{m.group(1)},{m.group(2)}'
            body = [f'{op:<8}{self.expr(args)}'.rstrip()]
        body[-1] += cmt
        if label and not out[-1].endswith(':'):
            pass
        return out + [ind + b for b in body]


def main():
    src, dst = sys.argv[1], sys.argv[2]
    c = Conv()
    lines = []
    for raw in open(src, encoding='latin-1'):
        lines += c.line(raw)
    open(dst, 'w', encoding='latin-1').write('\n'.join(lines) + '\n')


if __name__ == '__main__':
    main()

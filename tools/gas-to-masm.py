#!/usr/bin/env python3
"""Translate the x86-64 assembly interface from GNU as to MASM (ml64).

    python gas-to-masm.py x86-64.s x86-64.asm

The input is what src/microcode/cmpauxmd/x86-64.m4 expands to for 64-bit
Windows (gen-cmpauxmd.sh); the output lets the Microsoft toolchain build
the microcode with its own assembler.  Both files are committed, so a
build needs neither m4 nor Python.

Only the subset of AT&T syntax that file uses is understood, and anything
else stops the translation with an error rather than guessing.  Check a
new translation with check-masm.ps1, in this folder, which disassembles
both and compares them: the instructions must be the same.
"""

import re
import sys

SIZE_PTR = {'b': 'byte ptr', 'w': 'word ptr', 'l': 'dword ptr',
            'q': 'qword ptr'}

# Integer instructions written with a size suffix in AT&T syntax.
SUFFIXED = {'mov', 'cmp', 'and', 'or', 'xor', 'add', 'sub', 'shr', 'shl',
            'sar', 'sal', 'ror', 'rol', 'push', 'pop', 'lea', 'test',
            'neg', 'not', 'imul', 'inc', 'dec'}

# Instructions written without a suffix, with the size of their memory
# operand (None: the operand has no size, as for fnstenv).
UNSUFFIXED = {
    'movsd': 'qword ptr', 'addsd': 'qword ptr', 'subsd': 'qword ptr',
    'mulsd': 'qword ptr', 'divsd': 'qword ptr', 'ucomisd': 'qword ptr',
    'movaps': 'xmmword ptr',
    'fnstcw': 'word ptr', 'fldcw': 'word ptr', 'fnstsw': 'word ptr',
    'stmxcsr': 'dword ptr', 'ldmxcsr': 'dword ptr',
    'fnstenv': None, 'fldenv': None,
    'enter': None, 'leave': None, 'ret': None, 'fwait': None,
    'fnclex': None,
}

JUMPS = {'jmp', 'call', 'je', 'jne', 'jz', 'jnz', 'jp', 'jnp', 'jo', 'jno',
         'js', 'jns', 'jl', 'jle', 'jg', 'jge', 'jb', 'jbe', 'ja', 'jae'}

REGISTER = re.compile(r'%([a-z][a-z0-9]*)$')
MEMORY = re.compile(r'^(-?[A-Za-z0-9_]*)\(([^)]*)\)$')


class Unsupported(Exception):
    pass


def number(text):
    """An AT&T number as MASM's: hex with an h suffix; values of 2^63 and
    up as the negative numbers they are (ml64 rejects them otherwise)."""
    negative = text.startswith('-')
    if negative:
        text = text[1:]
    value = int(text, 16) if text.lower().startswith('0x') else int(text)
    if negative:
        value = -value
    if value >= 1 << 63:
        value -= 1 << 64
    if value < 0x10000:
        return str(value)
    return '0%xh' % value


def operand(text, size, symbols):
    """Translate one AT&T operand; SIZE is the PTR for a memory operand."""
    text = text.strip()
    m = REGISTER.match(text)
    if m:
        return m.group(1)
    if text.startswith('$'):
        if not re.match(r'^-?(0x[0-9a-fA-F]+|[0-9]+)$', text[1:]):
            raise Unsupported('immediate ' + text)
        return number(text[1:])
    m = MEMORY.match(text)
    if m:
        disp, inside = m.group(1), m.group(2)
        parts = [p.strip() for p in inside.split(',')]
        prefix = (size + ' ') if size else ''
        if parts == ['%rip']:
            if not re.match(r'^[A-Za-z_][A-Za-z_0-9]*$', disp):
                raise Unsupported('rip-relative ' + text)
            symbols.add(disp)
            return prefix + disp
        if len(parts) == 1 and REGISTER.match(parts[0]):
            terms = [REGISTER.match(parts[0]).group(1)]
        elif (len(parts) == 3 and REGISTER.match(parts[0])
              and REGISTER.match(parts[1]) and parts[2] in '1248'):
            terms = [REGISTER.match(parts[0]).group(1),
                     REGISTER.match(parts[1]).group(1) + '*' + parts[2]]
        else:
            raise Unsupported('memory operand ' + text)
        address = '+'.join(terms)
        if disp:
            if not re.match(r'^-?[0-9]+$', disp):
                raise Unsupported('displacement ' + text)
            d = int(disp)
            if d > 0:
                address += '+%d' % d
            elif d < 0:
                address += '-%d' % -d
        return '%s[%s]' % (prefix, address)
    raise Unsupported('operand ' + text)


def split_operands(text):
    out, depth, current = [], 0, ''
    for ch in text:
        if ch == '(':
            depth += 1
        elif ch == ')':
            depth -= 1
        if ch == ',' and depth == 0:
            out.append(current)
            current = ''
        else:
            current += ch
    if current.strip():
        out.append(current)
    return out


def instruction(mnemonic, operands, symbols, labels_used):
    ops = split_operands(operands)
    if mnemonic in JUMPS:
        (target,) = ops
        target = target.strip()
        if target.startswith('*'):
            return '%s %s' % (mnemonic, operand(target[1:], 'qword ptr',
                                                 symbols))
        if not re.match(r'^[A-Za-z_][A-Za-z_0-9]*$', target):
            raise Unsupported('jump target ' + target)
        labels_used.add(target)
        return '%s %s' % (mnemonic, target)
    if mnemonic == 'movsbq':          # sign-extend a byte to 64 bits
        src, dst = ops
        return 'movsx %s, %s' % (operand(dst, None, symbols),
                                 operand(src, 'byte ptr', symbols))
    if mnemonic == 'cvtsi2sdq':       # a 64-bit integer to a double
        src, dst = ops
        return 'cvtsi2sd %s, %s' % (operand(dst, None, symbols),
                                    operand(src, 'qword ptr', symbols))
    if mnemonic in UNSUFFIXED:
        size = UNSUFFIXED[mnemonic]
    elif mnemonic[:-1] in SUFFIXED and mnemonic[-1] in SIZE_PTR:
        size = SIZE_PTR[mnemonic[-1]]
        if mnemonic[:-1] == 'lea':
            size = None
        mnemonic = mnemonic[:-1]
    else:
        raise Unsupported('instruction ' + mnemonic)
    # AT&T order is source first; Intel order is destination first, except
    # that GNU as keeps the order of two immediates (enter).
    if mnemonic != 'enter':
        ops = list(reversed(ops))
    translated = [operand(o, size, symbols) for o in ops]
    return (mnemonic + ' ' + ', '.join(translated)).rstrip()


def translate(lines):
    # The first line names the x86-64.m4 the input comes from, by its
    # SHA-256 (gen-cmpauxmd.sh); the build checks both files' copies.
    made = []
    if lines and lines[0].startswith('#'):
        made = ['; ' + lines[0][1:].strip()]
    out = []
    publics, symbols, labels_used, defined = [], set(), set(), set()
    section = None
    for number_, raw in enumerate(lines[len(made):], 1 + len(made)):
        line = raw.rstrip('\n')
        code, _, comment = line.partition('#')
        comment = comment.strip()
        tail = ('\t; ' + comment) if comment else ''
        stripped = code.strip()
        try:
            if not stripped:
                out.append(('; ' + comment) if comment else '')
                continue
            m = re.match(r'^([A-Za-z_][A-Za-z_0-9]*):\s*(.*)$', stripped)
            if m:
                label, rest = m.group(1), m.group(2)
                defined.add(label)
                if rest.startswith('.double'):
                    value = rest.split(None, 1)[1].strip()
                    out.append('%s real8 %s%s' % (label, value, tail))
                elif rest:
                    raise Unsupported('label with ' + rest)
                else:
                    out.append(label + ':' + tail)
                continue
            directive, _, args = stripped.partition(' ')
            if '\t' in directive:
                directive, _, more = directive.partition('\t')
                args = more + ' ' + args
            args = args.strip()
            if directive == '.file':
                continue
            if directive == '.data':
                section = 'data'
                out.append('.data')
                continue
            if directive == '.text':
                section = 'code'
                out.append('.code')
                continue
            if directive == '.align':
                out.append('align ' + args)
                continue
            if directive == '.globl':
                publics.append(args)
                continue
            if directive == '.comm':
                name, size = [a.strip() for a in args.split(',')]
                if section != 'data' or size != '8':
                    raise Unsupported('.comm ' + args)
                defined.add(name)
                out.append('%s dq 0%s' % (name, tail))
                continue
            if directive.startswith('.'):
                raise Unsupported('directive ' + directive)
            out.append('\t' + instruction(directive, args, symbols,
                                          labels_used) + tail)
        except Unsupported as e:
            sys.exit('line %d: cannot translate (%s): %s'
                     % (number_, e, line.strip()))
    undefined_jumps = labels_used - defined
    if undefined_jumps:
        sys.exit('jumps to labels not in the file: '
                 + ' '.join(sorted(undefined_jumps)))
    head = ['; The x86-64 assembly interface for MASM (ml64), translated',
            '; from cmpauxmd/x86-64.s by tools/gas-to-masm.py:',
            '; do not edit.  See src/microcode/cmpauxmd/x86-64.m4.'] + made + [
            '',
            'option casemap:none',
            '']
    head += ['extrn %s:qword' % s for s in sorted(symbols - defined)]
    head += [''] + ['public %s' % p for p in publics] + ['']
    return '\n'.join(head + out + ['', 'end', ''])


def main():
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    with open(sys.argv[1]) as f:
        text = translate(f.readlines())
    with open(sys.argv[2], 'w', newline='') as f:
        f.write(text)


if __name__ == '__main__':
    main()

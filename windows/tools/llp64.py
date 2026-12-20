"""Rewrite the C type `long` to pointer-sized types in MIT/GNU Scheme's
microcode, for LLP64 targets (64-bit Windows), where long is 32 bits.

The microcode assumes sizeof (long) == sizeof (void *): SCHEME_OBJECT is
`unsigned long`, fixnums travel in `long`.  On LP64 systems (GNU/Linux,
macOS, BSD, Cygwin) intptr_t and uintptr_t *are* long and unsigned long,
so this rewrite changes nothing there.

Rules, applied outside comments, string and character literals and
#include lines:
  long long, unsigned long long, long double   unchanged
  unsigned long [int], long unsigned [int]      uintptr_t
  [signed] long [int], long signed [int]        intptr_t
  LONG_MIN, LONG_MAX, ULONG_MAX                 INTPTR_MIN, INTPTR_MAX, UINTPTR_MAX

  SIZEOF_UNSIGNED_LONG, SIZEOF_LONG             SIZEOF_UINTPTR_T, SIZEOF_INTPTR_T
  123UL, 0x10UL, 123LU                          UINTPTR_C (123) ...
  123L                                          INTPTR_C (123)
    (except C/POSIX version numbers such as 201112L)
  "%ld", "%#lx" ... in string literals          "%" PRIdPTR, "%#" PRIxPTR ...

INTPTR_C and UINTPTR_C are defined in confshared.h: the L/UL suffix where
long is pointer-sized, LL/ULL on LLP64.  PRIdPTR is "ld" on LP64.

  python llp64.py [--report] [--no-formats] FILE...

--no-formats leaves printf formats alone (for the nt* files, where %lu
often prints a DWORD, which stays 32 bits on Windows).
"""

import re
import sys

TYPE_RE = re.compile(
    r'\b(?:unsigned\s+long\s+long(?:\s+int)?'
    r'|long\s+long(?:\s+int)?'
    r'|long\s+double'
    r'|unsigned\s+long(?:\s+int)?'
    r'|long\s+unsigned(?:\s+int)?'
    r'|signed\s+long(?:\s+int)?'
    r'|long\s+signed(?:\s+int)?'
    r'|long\s+int'
    r'|long)\b')
LIMIT_RE = re.compile(r'\b(LONG_MIN|LONG_MAX|ULONG_MAX)\b')
LIMITS = {'LONG_MIN': 'INTPTR_MIN', 'LONG_MAX': 'INTPTR_MAX',
          'ULONG_MAX': 'UINTPTR_MAX'}
LITERAL_RE = re.compile(r'\b(?:0[xX][0-9a-fA-F]+|\d+)(?:[uU][lL]|[lL][uU]?)\b')
FORMAT_RE = re.compile(r'%[-+ #0-9.*]*l[diouxX]')


def mask(text, spans=None):
    """Return TEXT with comments, string/char literals and #include
    targets replaced by spaces (newlines kept), so offsets still match.
    If SPANS is a list, append the (start, end) of each string literal."""
    out = list(text)
    i, n = 0, len(text)
    line_start = True
    while i < n:
        c = text[i]
        if line_start:
            m = re.match(r'[ \t]*#[ \t]*include\b[^\n]*', text[i:])
            if m:
                for k in range(i, i + m.end()):
                    out[k] = ' '
                i += m.end()
                continue
        line_start = (c == '\n')
        if text.startswith('/*', i):
            j = text.find('*/', i + 2)
            j = n if j < 0 else j + 2
            for k in range(i, j):
                if text[k] != '\n':
                    out[k] = ' '
            i = j
        elif text.startswith('//', i):
            j = text.find('\n', i)
            j = n if j < 0 else j
            for k in range(i, j):
                out[k] = ' '
            i = j
        elif c in '"\'':
            j = i + 1
            while j < n and text[j] != c and text[j] != '\n':
                j += 2 if text[j] == '\\' else 1
            for k in range(i + 1, min(j, n)):
                out[k] = ' '
            if c == '"' and spans is not None:
                spans.append((i, min(j + 1, n)))
            i = j + 1
        else:
            i += 1
    return ''.join(out)


def strings_only(text, masked):
    """Characters of TEXT inside string literals (for format reports)."""
    return [(m.start(), m.group()) for m in FORMAT_RE.finditer(text)
            if masked[m.start()] == ' ']


SIZEOF_RE = re.compile(r'\b(SIZEOF_UNSIGNED_LONG|SIZEOF_LONG)\b')
SIZEOFS = {'SIZEOF_UNSIGNED_LONG': 'SIZEOF_UINTPTR_T',
           'SIZEOF_LONG': 'SIZEOF_INTPTR_T'}
LITERAL_PARTS_RE = re.compile(
    r'\b(0[xX][0-9a-fA-F]+|\d+)([uU][lL]|[lL][uU]|[lL])\b')
VERSION_LINE_RE = re.compile(r'__STDC_VERSION__|_POSIX|_XOPEN')
FORMAT_PARTS_RE = re.compile(r'%([-+ #0-9.*]*)l([diouxX])')


def rewrite_format(lit):
    """Split a string literal around each %l conversion."""
    return FORMAT_PARTS_RE.sub(
        lambda m: '%' + m.group(1) + '" PRI' + m.group(2) + 'PTR "', lit)


def rewrite(text, formats=True):
    spans = []
    masked = mask(text, spans)
    edits = []
    for m in TYPE_RE.finditer(masked):
        words = m.group().split()
        if words[-1] == 'double' or words.count('long') == 2:
            continue
        repl = 'uintptr_t' if 'unsigned' in words else 'intptr_t'
        edits.append((m.start(), m.end(), repl))
    for m in LIMIT_RE.finditer(masked):
        edits.append((m.start(), m.end(), LIMITS[m.group()]))
    for m in SIZEOF_RE.finditer(masked):
        edits.append((m.start(), m.end(), SIZEOFS[m.group()]))
    for m in LITERAL_PARTS_RE.finditer(masked):
        ls = text.rfind('\n', 0, m.start()) + 1
        le = text.find('\n', m.end())
        if VERSION_LINE_RE.search(text[ls:le if le >= 0 else len(text)]):
            continue
        macro = 'INTPTR_C' if m.group(2) in ('l', 'L') else 'UINTPTR_C'
        edits.append((m.start(), m.end(), '%s (%s)' % (macro, m.group(1))))
    for s, e in (spans if formats else []):
        lit = text[s:e]
        new = rewrite_format(lit)
        if new != lit:
            edits.append((s, e, new))
    edits.sort()
    out, last = [], 0
    for s, e, r in edits:
        out.append(text[last:s])
        out.append(r)
        last = e
    out.append(text[last:])
    return ''.join(out), len(edits), masked


def line_of(text, pos):
    return text.count('\n', 0, pos) + 1


def main(argv):
    report = '--report' in argv
    formats = '--no-formats' not in argv
    files = [a for a in argv if a not in ('--report', '--no-formats')]
    total = 0
    for f in files:
        with open(f, encoding='latin-1', newline='') as fh:
            text = fh.read()
        new, n, masked = rewrite(text, formats)
        total += n
        if report:
            for m in LITERAL_RE.finditer(masked):
                print('%s:%d: literal %s' % (f, line_of(text, m.start()), m.group()))
            for pos, fmt in strings_only(text, masked):
                print('%s:%d: format %s' % (f, line_of(text, pos), fmt))
        elif new != text:
            with open(f, 'w', encoding='latin-1', newline='') as fh:
                fh.write(new)
    if not report:
        print('%d replacements in %d files' % (total, len(files)), file=sys.stderr)


if __name__ == '__main__':
    main(sys.argv[1:])

#!/bin/sh
# Regenerate cmpauxmd-x86-64.s (GNU as syntax, for MinGW-w64) from
# src/microcode/cmpauxmd/x86-64.m4, with the definitions upstream's
# configure gives m4 for 64-bit Windows.  Run it (any m4: MSYS2, WSL,
# Linux) after changing x86-64.m4; then make the .asm (MASM, for MSVC)
# with windows/tools/gas-to-masm.py and compare the two with
# windows/tools/check-masm.ps1.  Both are committed, so building needs
# neither m4 nor Python.
set -e
here=$(cd "$(dirname "$0")" && pwd)
{ echo 'define(SUPPRESS_LEADING_UNDERSCORE,1)'; echo 'define(WIN64_ABI,1)'
  sed -e '/^#/D' "$here/../../src/microcode/cmpauxmd/x86-64.m4"; } |
  ${M4:-m4} > "$here/cmpauxmd-x86-64.s.tmp"
mv -f "$here/cmpauxmd-x86-64.s.tmp" "$here/cmpauxmd-x86-64.s"

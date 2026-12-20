#!/bin/sh
# Regenerate the x86-64 assembly interface for Windows from
# src/microcode/cmpauxmd/x86-64.m4.  The outputs are committed, so building
# never needs m4; run this (with any m4: Cygwin, MSYS2, Linux) after
# changing x86-64.m4.
#   cmpauxmd-x86-64.s    GNU as syntax (MinGW-w64, clang)
set -e
here=$(cd "$(dirname "$0")" && pwd)
mc="$here/../../src/microcode"
M4=${M4:-m4}
gen () {   # out defines...
    out=$1; shift
    { for d in "$@"; do echo "define($d)"; done
      sed -e '/^#/D' "$mc/cmpauxmd/x86-64.m4"; } | $M4 | sed -e 's/^$//' > "$out.tmp"
    mv -f "$out.tmp" "$out"
}
gen "$here/cmpauxmd-x86-64.s" SUPPRESS_LEADING_UNDERSCORE,1 WIN64_ABI,1

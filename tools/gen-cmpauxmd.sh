#!/bin/sh
# Regenerate src/microcode/cmpauxmd.s (GNU as syntax, for MinGW-w64)
# from cmpauxmd/x86-64.m4, with the definitions upstream's configure
# gives m4 for 64-bit Windows.  Run it (any m4: MSYS2, WSL, Linux) after
# changing x86-64.m4; then make the .asm (MASM, for MSVC) with
# gas-to-masm.py and compare the two with check-masm.ps1.  Both are
# committed, so building needs neither m4 nor Python.
# The first line of cmpauxmd.s names the x86-64.m4 it comes from by its
# SHA-256, which the build checks (src/microcode/CMakeLists.txt).
set -e
dir=$(cd "$(dirname "$0")/../src/microcode" && pwd)
sha256=$( (sha256sum "$dir/cmpauxmd/x86-64.m4" 2>/dev/null ||
           shasum -a 256 "$dir/cmpauxmd/x86-64.m4") | cut -c1-64)
{ echo "# From x86-64.m4 with SHA-256 $sha256 (tools/gen-cmpauxmd.sh): do not edit."
  { echo 'define(SUPPRESS_LEADING_UNDERSCORE,1)'; echo 'define(WIN64_ABI,1)'
    sed -e '/^#/D' "$dir/cmpauxmd/x86-64.m4"; } | ${M4:-m4}; } > "$dir/cmpauxmd.s.tmp"
mv -f "$dir/cmpauxmd.s.tmp" "$dir/cmpauxmd.s"

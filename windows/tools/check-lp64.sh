#!/bin/bash
# Check that this branch still builds and works on x86-64 GNU/Linux (an
# LP64 system, where long is 64 bits), since it changes shared microcode
# files.  It builds the release's microcode and this branch's side by
# side, compares their compiler warnings, and runs the upstream tests
# with each, using the release's compiled runtime.  Run it on Linux or in
# WSL, from the repository:
#
#   windows/tools/check-lp64.sh [WORK-DIR]
#
# Needs gcc, make and m4 (M4=/path/to/m4 to use another one), and the
# release tarball, which build.cmd downloads into build/downloads.
set -e
repo=$(cd "$(dirname "$0")/../.." && pwd)
work=${1:-/tmp/mit-scheme-lp64}
tarball=$repo/build/downloads/mit-scheme-12.1-x86-64.tar.gz
[ -f "$tarball" ] || { echo "missing $tarball" >&2; exit 1; }

rm -rf "$work"; mkdir -p "$work/bin"
if [ -n "$M4" ]; then
  printf '#!/bin/sh\nexec "%s" "$@"\n' "$M4" > "$work/bin/m4"
  chmod +x "$work/bin/m4"
  export PATH=$work/bin:$PATH
fi
command -v m4 > /dev/null || { echo "m4 is needed" >&2; exit 1; }

for tree in release branch; do
  mkdir -p "$work/$tree"
  tar -xzf "$tarball" -C "$work/$tree"
done
(cd "$repo" && git archive HEAD src/microcode tests) |
  tar -xf - -C "$work/branch/mit-scheme-12.1"

for tree in release branch; do
  cd "$work/$tree/mit-scheme-12.1/src/microcode"
  ./configure --enable-native-code=x86-64 > "$work/$tree-configure.log" 2>&1 ||
    { tail -30 "$work/$tree-configure.log"; exit 1; }
  # The bundled termcap is K&R C, which recent GCC refuses with -Werror.
  sed -i 's/ -Werror$/ -Wno-error -Werror=incompatible-pointer-types/' Makefile
  nice -n 19 make -j"$(nproc)" > "$work/$tree-make.log" 2>&1 ||
    { grep -E -A5 'error:|Error [0-9]' "$work/$tree-make.log" | head -40; exit 1; }
  grep 'warning:' "$work/$tree-make.log" | sed -E 's/:[0-9]+:[0-9]+:/:/' |
    sort -u > "$work/$tree-warnings.txt" || true
done
echo "warnings only in the branch:"
comm -13 "$work/release-warnings.txt" "$work/branch-warnings.txt"

# The FFI test builds a C library with autotools.
tests=$work/branch/mit-scheme-12.1/tests
sed -i '/"ffi\/test-ffi"/d' "$tests/check.scm"
status=0
for tree in release branch; do
  (cd "$tests" &&
   printf '(load "check.scm")\n(%%exit 0)\n' |
     FAST=y timeout 3600 nice -n 19 \
       "$work/$tree/mit-scheme-12.1/src/microcode/scheme" \
       --library "$work/release/mit-scheme-12.1/src/lib" --band all.com \
       --no-init-file > "$work/$tree-check.log" 2>&1) || status=1
  echo "$tree: $(grep -c '^PASSED:' "$work/$tree-check.log") test files passed," \
       "$(grep -c '^FAILED:' "$work/$tree-check.log") failed"
  grep '^FAILED:' "$work/$tree-check.log" || true
done
exit $status

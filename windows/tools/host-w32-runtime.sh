#!/bin/bash
# Bootstrap helper: prepare a runtime directory for the native Windows
# microcode, using a Cygwin build of MIT/GNU Scheme 12.1 as the host.
#
# Starts from the x86-64 dist's compiled runtime (its native code does
# not depend on the C ABI, so it loads under either microcode), copies
# in this branch's changed runtime sources, then on the host:
#   - syntaxes and compiles the changed files;
#   - generates runtime-w32.pkd, the package set for os-type nt.
#
# Run from Cygwin bash:  host-w32-runtime.sh DIST_SRC OUT_DIR
#   DIST_SRC  the built Cygwin 12.1 source tree (has microcode/scheme,
#             lib/all.com and runtime/*.com)
#   OUT_DIR   where to put the runtime directory (made fresh)
set -euo pipefail

DIST_SRC=$1
OUT=$2
HERE=$(cd "$(dirname "$0")" && pwd)
PORT_SRC=$(cd "$HERE/../../src" && pwd)

# Runtime files this branch changes or adds, relative to 12.1.
CHANGED="pathname ntprm ntdir dos-pathname win32-registry"

rm -rf "$OUT"
mkdir -p "$OUT"
cp -p "$DIST_SRC"/runtime/* "$OUT"/
for f in $CHANGED; do
    cp "$PORT_SRC/runtime/$f.scm" "$OUT/"
    rm -f "$OUT/$f".{bin,ext,com,bci}
done
cp "$PORT_SRC/runtime/runtime.pkg" "$OUT/"

files=""
for f in $CHANGED; do files="$files \"$f\""; done

cd "$OUT"
MITSCHEME_LIBRARY_PATH="$DIST_SRC/lib" \
nice -n 19 "$DIST_SRC/microcode/scheme" --band all.com --batch-mode \
    --no-init-file <<EOF
(begin
  (fluid-let ((sf/default-syntax-table (->environment '(runtime))))
    (for-each sf (list $files)))
  (load-option 'cref)
  (cref/generate-constructors "runtime" 'nt)
  (for-each (lambda (f) (compile-bin-file f)) (list $files))
  (%exit 0))
EOF
ls -l runtime-w32.pkd

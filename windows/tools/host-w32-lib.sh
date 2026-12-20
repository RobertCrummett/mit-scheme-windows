#!/bin/bash
# Bootstrap helper: prepare a library directory for the native Windows
# microcode, using a Cygwin build of MIT/GNU Scheme 12.1 as the host.
#
# Starts from the x86-64 dist's compiled code (native code that does not
# depend on the C ABI, so it loads under either microcode), copies in
# this branch's changed runtime sources, then on the host:
#   - syntaxes and compiles the changed runtime files;
#   - generates the package sets for os-type nt (*-w32.pkd).
# The bands (runtime.com, all.com) are then made by the native
# microcode itself; see make-bands.ps1.
#
# Run from Cygwin bash:  host-w32-lib.sh DIST_SRC OUT_LIB
#   DIST_SRC  the built Cygwin 12.1 source tree (has microcode/scheme,
#             lib/all.com, runtime/*.com, compiler/..., ...)
#   OUT_LIB   the library directory to make (made fresh)
set -euo pipefail

DIST_SRC=$1
OUT=$2
HERE=$(cd "$(dirname "$0")" && pwd)
PORT_SRC=$(cd "$HERE/../../src" && pwd)

# Runtime files this branch changes or adds, relative to 12.1.
CHANGED="pathname ntprm ntdir dos-pathname win32-registry ntgraph reader"
# Subsystems with package descriptions, besides the runtime.
# In dependency order: compiler uses sf's definitions, ssp xml's.
SUBSYSTEMS="cref sf star-parser compiler sos xml ssp ffi"

rm -rf "$OUT"
mkdir -p "$OUT/runtime"
# -L: the dist has Cygwin symbolic links, which Windows cannot follow.
cp -pL "$DIST_SRC"/runtime/* "$OUT/runtime/"
for f in $CHANGED; do
    cp "$PORT_SRC/runtime/$f.scm" "$OUT/runtime/"
    rm -f "$OUT/runtime/$f".{bin,ext,com,bci}
done
cp "$PORT_SRC/runtime/runtime.pkg" "$OUT/runtime/"
for d in $SUBSYSTEMS libraries; do
    cp -prL "$DIST_SRC/$d" "$OUT/$d"
done
cp -L "$DIST_SRC/etc/optiondb.scm" "$OUT/"
# The ffi's C header (not needed by the native port, but optiondb's
# loaders look for the directory layout of an installation).
rm -f "$OUT"/*/Makefile "$OUT"/*/Makefile.in

files=""
for f in $CHANGED; do files="$files \"$f\""; done
subs=""
for d in $SUBSYSTEMS; do subs="$subs \"$d\""; done

cd "$OUT"
MITSCHEME_LIBRARY_PATH="$DIST_SRC/lib" \
nice -n 19 "$DIST_SRC/microcode/scheme" --band all.com --batch-mode \
    --no-init-file <<EOF
(begin
  (with-working-directory-pathname "runtime"
    (lambda ()
      (fluid-let ((sf/default-syntax-table (->environment '(runtime))))
	(for-each sf (list $files)))))
  (load-option 'cref)
  (with-working-directory-pathname "runtime"
    (lambda ()
      (cref/generate-constructors "runtime" 'nt)
      (for-each (lambda (f) (compile-bin-file f)) (list $files))))
  (for-each (lambda (d)
	      (with-working-directory-pathname d
		(lambda ()
		  (let ((pkg (car (directory-read "*.pkg"))))
		    (cref/generate-constructors (pathname-name pkg) 'nt)))))
	    (list $subs))
  (%exit 0))
EOF
ls -l */*-w32.pkd

# Make the library directory of the Windows build from MIT's x86-64
# release, with no Scheme but the one being built.  build-all.ps1 runs it:
#
#   make-lib.ps1 -Release build\sources\mit-scheme-12.1\src
#                -Exe build\msvc\mit-scheme.exe -Lib build\lib
#
# The release has the whole system compiled to native x86-64 code, which
# does not depend on the operating system, and a band for Unix.  What
# Windows needs besides is:
#   - this branch's runtime files that are new or changed (the NT
#     files, and a few shared ones), syntaxed and compiled;
#   - the package descriptions of the runtime and of the subsystems
#     for os-type nt (*-w32.pkd), which cref makes.
# Both are made by the release's own Unix band, run by the Windows
# microcode: with MITSCHEME_UNIX_BAND set the microcode says it is
# Unix, and paths are given in the form X:-less "/Users/...", which
# Windows takes as being on the current drive and the Unix runtime as
# absolute.  Then make-bands.ps1 cold-loads the Windows runtime.
param(
  [Parameter(Mandatory)] [string] $Release,
  [Parameter(Mandatory)] [string] $Exe,
  [Parameter(Mandatory)] [string] $Lib
)
. (Join-Path $PSScriptRoot 'common.ps1')
$Release = (Resolve-Path $Release).Path
$Exe = (Resolve-Path $Exe).Path
$Lib = [IO.Path]::GetFullPath($Lib)

# The subsystems with package descriptions, besides the runtime, in
# dependency order (the compiler uses sf's definitions, ssp xml's).
$subsystems = 'cref', 'sf', 'star-parser', 'compiler', 'sos', 'xml', 'ssp', 'ffi'

# 1. The release's compiled code.
if (Test-Path $Lib) { Remove-Item -Recurse -Force $Lib }
New-Item -ItemType Directory -Force $Lib | Out-Null
foreach ($d in @('runtime') + $subsystems + 'libraries') {
  Copy-Item -Recurse (Join-Path $Release $d) (Join-Path $Lib $d)
}
Copy-Item (Join-Path $Release 'etc\optiondb.scm') $Lib

# 2. This branch's runtime files: those that are new or differ from the
#    release's, and that the runtime's package description names.  Line
#    endings do not count: a checkout may have CRLF (core.autocrlf).
function Get-TextWithoutCR([string] $path) {
  [IO.File]::ReadAllText($path).Replace("`r`n", "`n")
}
$pkg = Get-Content -Raw (Join-Path $RepoRoot 'src\runtime\runtime.pkg')
$changed = @(Get-ChildItem (Join-Path $RepoRoot 'src\runtime\*.scm') | Where-Object {
  $released = Join-Path $Release "runtime\$($_.Name)"
  ($pkg -match ('"' + [regex]::Escape($_.BaseName) + '"')) -and
    (-not (Test-Path $released) -or
     ((Get-TextWithoutCR $_.FullName) -cne (Get-TextWithoutCR $released)))
} | ForEach-Object { $_.BaseName })
"runtime files to compile: $($changed -join ' ')"
foreach ($f in $changed) {
  foreach ($ext in 'bin', 'ext', 'com', 'bci') {
    Remove-Item -Force -ErrorAction SilentlyContinue (Join-Path $Lib "runtime\$f.$ext")
  }
  Copy-Item (Join-Path $RepoRoot "src\runtime\$f.scm") (Join-Path $Lib 'runtime')
}
Copy-Item -Force (Join-Path $RepoRoot 'src\runtime\runtime.pkg') (Join-Path $Lib 'runtime')

# 3. Compile them, and make the package descriptions, with the release's
#    Unix band, in Unix-style paths (it cannot parse the working
#    directory it starts in).  An error leaves Scheme in its error REPL,
#    which exits with code 14 at the end of the input.
$tmp = Join-Path $Lib 'tmp'
New-Item -ItemType Directory -Force $tmp | Out-Null
$files = ($changed | ForEach-Object { ConvertTo-SchemeString $_ }) -join ' '
$subs = ($subsystems | ForEach-Object { ConvertTo-SchemeString $_ }) -join ' '
$libUnix = ConvertTo-UnixStylePath $Lib
Invoke-Program -Name 'make-lib' -Exe $Exe -WorkDir $Lib -Arguments @(
    '--library', $libUnix, '--band', (ConvertTo-UnixStylePath (Join-Path $Release 'lib\all.com')),
    '--batch-mode', '--no-init-file') `
  -Environment @{ HOME = $libUnix; TMPDIR = (ConvertTo-UnixStylePath $tmp); MITSCHEME_UNIX_BAND = '1' } `
  -InputText @"
(begin
  (set-working-directory-pathname! $(ConvertTo-SchemeString "$libUnix/" -Utf8Bytes))
  (load-option '*parser)		;its macros, as in runtime.sf
  (with-working-directory-pathname "runtime"
    (lambda ()
      (fluid-let ((sf/default-syntax-table (->environment '(runtime))))
        (for-each sf (list $files)))))
  (load-option 'cref)
  (with-working-directory-pathname "runtime"
    (lambda ()
      (cref/generate-constructors "runtime" 'nt)
      (for-each compile-bin-file (list $files))))
  (for-each (lambda (d)
              (with-working-directory-pathname d
                (lambda ()
                  (let ((pkg (car (directory-read "*.pkg"))))
                    (cref/generate-constructors (pathname-name pkg) 'nt)))))
            (list $subs)))
"@
Remove-Item -Recurse -Force $tmp

foreach ($d in @('runtime') + $subsystems) {
  if (-not (Get-ChildItem (Join-Path $Lib "$d\*-w32.pkd"))) { throw "no package description in $d" }
}

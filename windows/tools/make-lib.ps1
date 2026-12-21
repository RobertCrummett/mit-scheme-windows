# Make the library directory of the native Windows build from MIT's
# x86-64 release, with no Scheme but the one being built.
#
# The release (mit-scheme-12.1-x86-64.tar.gz) has the whole system
# compiled to native x86-64 code, which does not depend on the operating
# system, and a band for Unix.  What Windows needs besides is:
#   - this branch's runtime files that are new or changed (the NT
#     files, and a few shared ones), syntaxed and compiled;
#   - the package descriptions of the runtime and of the subsystems
#     for os-type nt (*-w32.pkd), which cref makes.
# Both are made by the release's own Unix band, run by the Windows
# microcode: with MITSCHEME_UNIX_BAND set the microcode says it is
# Unix, and paths are given in the form X:-less "/Users/...", which
# Windows takes as being on the current drive and the Unix runtime as
# absolute.  Then make-bands.ps1 cold-loads the Windows runtime.
#
#   make-lib.ps1 -Tarball mit-scheme-12.1-x86-64.tar.gz
#                [-Exe build\mingw\mit-scheme.exe] [-Out build\w32\lib]
#                [-Work build\w32\dist]
param(
  [Parameter(Mandatory = $true)] [string] $Tarball,
  [string] $Exe = "$PSScriptRoot\..\..\build\mingw\mit-scheme.exe",
  [string] $Out = "$PSScriptRoot\..\..\build\w32\lib",
  [string] $Work = "$PSScriptRoot\..\..\build\w32\dist",
  [int] $Timeout = 3600
)
$ErrorActionPreference = 'Stop'
$root = (Resolve-Path "$PSScriptRoot\..\..").Path
$Tarball = (Resolve-Path $Tarball).Path
$Exe = (Resolve-Path $Exe).Path
$Out = [IO.Path]::GetFullPath($Out)
$Work = [IO.Path]::GetFullPath($Work)
$run = Join-Path $PSScriptRoot 'run.ps1'

# The subsystems with package descriptions, besides the runtime, in
# dependency order (the compiler uses sf's definitions, ssp xml's).
$subsystems = 'cref', 'sf', 'star-parser', 'compiler', 'sos', 'xml', 'ssp', 'ffi'

function Get-UnixStylePath([string] $path) {
  $full = [IO.Path]::GetFullPath($path)
  if ($full -notmatch '^[A-Za-z]:\\') { throw "not a path on a drive: $full" }
  return ($full.Substring(2) -replace '\\', '/')
}

# 1. Unpack the release (once).  Windows' tar cannot make its symbolic
#    links without privileges, so they are replaced by copies of their
#    targets.
$dist = Join-Path $Work 'mit-scheme-12.1\src'
if (-not (Test-Path (Join-Path $dist 'lib\all.com'))) {
  "unpacking $Tarball"
  New-Item -ItemType Directory -Force $Work | Out-Null
  # tar complains about each link it cannot make; that is expected.
  $ErrorActionPreference = 'Continue'
  & tar.exe -xzf $Tarball -C $Work 2>&1 | Out-Null
  $ErrorActionPreference = 'Stop'
  $links = & tar.exe -tvzf $Tarball | Where-Object { $_ -like 'l*' } |
    ForEach-Object {
      $name = ($_ -split '\s+', 9)[8]
      $parts = $name -split ' -> ', 2
      [pscustomobject]@{ Path = (Join-Path $Work $parts[0]); Target = $parts[1] }
    }
  # A link may point through another (compiler/make.com -> machine/...),
  # so repeat until nothing more can be copied.
  do {
    $progress = $false
    foreach ($link in $links) {
      if (Test-Path -LiteralPath $link.Path) { continue }
      $target = Join-Path (Split-Path $link.Path) $link.Target
      if (Test-Path -LiteralPath $target) {
        Copy-Item -Recurse -LiteralPath $target -Destination $link.Path
        $progress = $true
      }
    }
  } while ($progress)
  foreach ($f in 'lib\all.com', 'runtime\make.com', 'compiler\make.com', 'etc\optiondb.scm') {
    if (-not (Test-Path (Join-Path $dist $f))) { throw "unpacking failed: no $f" }
  }
}

# 2. The library: the release's compiled code, with this branch's new
#    and changed runtime files.
"making $Out"
if (Test-Path $Out) { Remove-Item -Recurse -Force $Out }
New-Item -ItemType Directory -Force (Join-Path $Out 'runtime') | Out-Null
Copy-Item (Join-Path $dist 'runtime\*') (Join-Path $Out 'runtime')
foreach ($d in $subsystems + 'libraries') {
  Copy-Item -Recurse (Join-Path $dist $d) (Join-Path $Out $d)
}
Copy-Item (Join-Path $dist 'etc\optiondb.scm') $Out
Get-ChildItem $Out -Recurse -Include 'Makefile', 'Makefile.in', '*.sh' |
  Remove-Item -Force

# A runtime file is compiled here if it is new or differs from the
# release's, and the runtime's package description names it.  Line
# endings do not count: a checkout may have CRLF (core.autocrlf).
function Get-TextWithoutCR([string]$path) {
  [System.IO.File]::ReadAllText($path).Replace("`r`n", "`n")
}
$pkg = Get-Content -Raw (Join-Path $root 'src\runtime\runtime.pkg')
$changed = @(Get-ChildItem (Join-Path $root 'src\runtime\*.scm') | Where-Object {
  $released = Join-Path $dist "runtime\$($_.Name)"
  ($pkg -match ('"' + [regex]::Escape($_.BaseName) + '"')) -and
    (-not (Test-Path $released) -or
     ((Get-TextWithoutCR $_.FullName) -cne (Get-TextWithoutCR $released)))
} | ForEach-Object { $_.BaseName })
"runtime files to compile: $($changed -join ' ')"
foreach ($f in $changed) {
  foreach ($ext in 'bin', 'ext', 'com', 'bci') {
    Remove-Item -Force -ErrorAction SilentlyContinue (Join-Path $Out "runtime\$f.$ext")
  }
  Copy-Item (Join-Path $root "src\runtime\$f.scm") (Join-Path $Out 'runtime')
}
Copy-Item (Join-Path $root 'src\runtime\runtime.pkg') (Join-Path $Out 'runtime')

# 3. Compile them, and make the package descriptions, with the
#    release's Unix band.
$hostBand = Join-Path $Out 'unix-host.com'
Copy-Item (Join-Path $dist 'lib\all.com') $hostBand
$tmp = Join-Path $Out 'tmp'
New-Item -ItemType Directory -Force $tmp | Out-Null
$files = ($changed | ForEach-Object { "`"$_`"" }) -join ' '
$subs = ($subsystems | ForEach-Object { "`"$_`"" }) -join ' '
$outUnix = Get-UnixStylePath $Out
$hostInput = @"
(set-working-directory-pathname! "$outUnix/")
(bind-condition-handler (list condition-type:error)
    (lambda (condition)
      (fresh-line)
      (display ";Build error: ")
      (display (condition/report-string condition))
      (newline)
      (%exit 70))
  (lambda ()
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
	      (list $subs))))
(%exit 0)
"@
$inputFile = Join-Path $tmp 'host.scm'
[IO.File]::WriteAllText($inputFile, $hostInput, (New-Object Text.UTF8Encoding($false)))

$saved = @{}
foreach ($v in 'HOME', 'TMPDIR', 'MITSCHEME_UNIX_BAND') {
  $saved[$v] = [Environment]::GetEnvironmentVariable($v)
}
try {
  $env:HOME = $outUnix
  $env:TMPDIR = Get-UnixStylePath $tmp
  $env:MITSCHEME_UNIX_BAND = '1'
  $log = Join-Path (Split-Path $Out) 'make-lib.log'
  $result = & $run -Exe $Exe -WorkDir $Out -InputFile $inputFile -Timeout $Timeout -- `
    --library $outUnix --band "$outUnix/unix-host.com" --batch-mode --no-init-file
  $result | Out-File -Encoding utf8 $log
} finally {
  foreach ($v in $saved.Keys) {
    [Environment]::SetEnvironmentVariable($v, $saved[$v])
  }
}
$tail = $result | Select-Object -Last 1
"host: $tail  (log: $log)"
if ($tail -notmatch 'exit code 0') { throw 'compiling with the Unix band failed' }
Remove-Item -Force $hostBand
Remove-Item -Recurse -Force $tmp

foreach ($d in @('runtime') + $subsystems) {
  if (-not (Get-ChildItem (Join-Path $Out "$d\*-w32.pkd"))) { throw "no package description in $d" }
}
Get-ChildItem (Join-Path $Out '*\*-w32.pkd') |
  ForEach-Object { '{0,-24} {1,10:N0} bytes' -f "$($_.Directory.Name)\$($_.Name)", $_.Length }

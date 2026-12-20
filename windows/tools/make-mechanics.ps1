# Make mechanics.com, the scmutils band for SICM, with the native
# microcode, in a library directory that has all.com (make-bands.ps1).
#
#   make-mechanics.ps1 -Scmutils <scmutils source directory>
#
# The scmutils directory is MIT's scmutils-src-20230902.tar.gz (or the
# binary distribution, scmutils-20230902.tar.gz, which has the same
# sources), unpacked.  It is copied to <lib>\scmutils, where:
#   - the two files that are symbolic links in MIT's tree, and so are
#     missing from its tarballs, are made: kernel\ghelper.scm is
#     ghelper-pro.scm and solve\solve.scm is nnsolve.scm (the same
#     choice as MIT's own band, whose definitions show it);
#   - the files in windows\scmutils replace their originals;
#   - scmutils is compiled with its own compile.scm;
#   - and loaded as its load.scm does, but without the Edwin and X11
#     options, which this build does not have, then windows\scmutils\
#     windows.scm (settings for Windows), and saved.
param(
  [Parameter(Mandatory = $true)] [string] $Scmutils,
  [string] $Exe = "$PSScriptRoot\..\..\build\mingw\mit-scheme.exe",
  [string] $Lib = "$PSScriptRoot\..\..\build\w32\lib",
  [int] $Timeout = 7200
)
$ErrorActionPreference = 'Stop'
$Exe = (Resolve-Path $Exe).Path
$Lib = (Resolve-Path $Lib).Path
$Scmutils = (Resolve-Path $Scmutils).Path
$overlay = (Resolve-Path "$PSScriptRoot\..\scmutils").Path
$dest = Join-Path $Lib 'scmutils'
$run = Join-Path $PSScriptRoot 'run.ps1'

if (Test-Path $dest) { Remove-Item -Recurse -Force $dest }
Copy-Item -Recurse $Scmutils $dest
# A binary distribution's own band (made for Unix) and compiled files.
Get-ChildItem -Recurse -File $dest -Include *.com, *.bci, *.bin, *.ext |
  Remove-Item -Force
foreach ($link in @(@('kernel\ghelper.scm', 'ghelper-pro.scm'),
                    @('solve\solve.scm', 'nnsolve.scm'))) {
  $to = Join-Path $dest $link[0]
  if (-not (Test-Path $to)) {
    Copy-Item (Join-Path (Split-Path $to) $link[1]) $to
  }
}
Get-ChildItem -Recurse -File $overlay -Filter *.scm | ForEach-Object {
  Copy-Item -Force $_.FullName (Join-Path $dest $_.FullName.Substring($overlay.Length + 1))
}

# Run Scheme forms in a fresh all.com; any error ends the run with code 70.
function Invoke-Step($name, $forms) {
  $in = Join-Path $env:TEMP "mit-scheme-$name-$PID.scm"
  @"
(bind-condition-handler (list condition-type:error)
    (lambda (condition)
      (fresh-line)
      (write-string ";Build error: ")
      (write-string (condition/report-string condition))
      (newline)
      (%exit 70))
  (lambda ()
$forms))
(%exit 0)
"@ | Set-Content -Path $in -Encoding ascii
  $out = & $run -Exe $Exe -WorkDir $dest -InputFile $in -Timeout $Timeout -- `
    --library $Lib --band all.com --batch-mode
  Remove-Item -Force $in
  $log = Join-Path (Split-Path $Lib) "$name.log"
  $out | Out-File -Encoding utf8 $log
  $tail = ($out | Select-Object -Last 1)
  "$name : $tail  (log: $log)"
  if ($tail -notmatch 'exit code 0') { throw "$name failed" }
}

Invoke-Step 'scmutils-compile' '(load "compile")'
$band = (Join-Path $Lib 'mechanics.com') -replace '\\', '/'
Invoke-Step 'mechanics-band' @"
(let ((load-option*
       (let ((load-option load-option))
	 (lambda (name #!optional no-error?)
	   (if (not (memq name '(edwin x11 x11-screen)))
	       (load-option name no-error?))))))
  (fluid-let ((load-option load-option*))
    (load "load")))
(load "windows" user-generic-environment)
(disk-save "$band")
"@
Get-Item (Join-Path $Lib 'mechanics.com') | ForEach-Object { '{0,-14} {1,12:N0} bytes' -f $_.Name, $_.Length }

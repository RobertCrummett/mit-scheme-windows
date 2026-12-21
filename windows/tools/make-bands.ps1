# Make the bands with the native microcode, in a library directory made
# by make-lib.ps1:
#   runtime.com  the cold-loaded runtime;
#   all.com      runtime.com with the compiler and sf loaded.
#
#   make-bands.ps1 [-Exe build\mingw\mit-scheme.exe] [-Lib build\w32\lib]
param(
  [string] $Exe = "$PSScriptRoot\..\..\build\mingw\mit-scheme.exe",
  [string] $Lib = "$PSScriptRoot\..\..\build\w32\lib",
  [int] $Timeout = 900
)
$ErrorActionPreference = 'Stop'
$Exe = (Resolve-Path $Exe).Path
$Lib = (Resolve-Path $Lib).Path
$run = Join-Path $PSScriptRoot 'run.ps1'
$tmp = Join-Path $env:TEMP "mit-scheme-bands-$PID"
New-Item -ItemType Directory -Force $tmp | Out-Null

function Invoke-Band($name, $workDir, $text, $schemeArgs) {
  $in = Join-Path $tmp "$name.scm"
  Set-Content -Path $in -Value $text -Encoding ascii
  $out = & $run -Exe $Exe -WorkDir $workDir -InputFile $in -Timeout $Timeout -- @schemeArgs
  $log = Join-Path (Split-Path $Lib) "$name.log"
  $out | Out-File -Encoding utf8 $log
  $tail = ($out | Select-Object -Last 1)
  "$name : $tail  (log: $log)"
  if ($tail -notmatch 'exit code 0') { throw "$name failed" }
}

Remove-Item -Force -ErrorAction SilentlyContinue (Join-Path $Lib 'runtime.com'), (Join-Path $Lib 'all.com')
Invoke-Band 'runtime-band' (Join-Path $Lib 'runtime') `
  '(begin (disk-save "../runtime.com") (%exit 0))' `
  @('--library', $Lib, '--fasl', 'make.com')
# all.com also has the REPL line editor (windows\repl), which switches
# itself on when Scheme starts on a terminal.
$editor = (Join-Path $PSScriptRoot '..\repl\install.scm' | Resolve-Path).Path -replace '\\', '/'
Invoke-Band 'all-band' $Lib `
  "(begin (load-option 'compiler) (load-option 'sf) (load `"$editor`") (disk-save `"all.com`") (%exit 0))" `
  @('--library', $Lib, '--band', 'runtime.com')
Get-ChildItem (Join-Path $Lib '*.com') | ForEach-Object { '{0,-14} {1,12:N0} bytes' -f $_.Name, $_.Length }
Remove-Item -Recurse -Force $tmp

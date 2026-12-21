# Make the bands with the Windows microcode, in a library directory made
# by make-lib.ps1.  build-all.ps1 runs it:
#
#   make-bands.ps1 -Exe build\msvc\mit-scheme.exe -Lib build\lib
#
#   runtime.com  the cold-loaded runtime;
#   all.com      runtime.com with the compiler, sf and the REPL line
#                editor (windows\repl), which switches itself on when
#                Scheme starts on a terminal.
param(
  [Parameter(Mandatory)] [string] $Exe,
  [Parameter(Mandatory)] [string] $Lib
)
. (Join-Path $PSScriptRoot 'common.ps1')
$Exe = (Resolve-Path $Exe).Path
$Lib = (Resolve-Path $Lib).Path

Remove-Item -Force -ErrorAction SilentlyContinue (Join-Path $Lib 'runtime.com'), (Join-Path $Lib 'all.com')
Invoke-Program -Name 'runtime-band' -Exe $Exe -WorkDir (Join-Path $Lib 'runtime') `
  -Arguments '--library', $Lib, '--fasl', 'make.com' `
  -InputText '(disk-save "../runtime.com")'
$editor = ConvertTo-SchemeString (Join-Path $RepoRoot 'windows\repl\install.scm')
Invoke-Program -Name 'all-band' -Exe $Exe -WorkDir $Lib `
  -Arguments '--library', $Lib, '--band', 'runtime.com' `
  -InputText "(begin (load-option 'compiler) (load-option 'sf) (load $editor) (disk-save `"all.com`"))"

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
# The editor is compiled (interpreted, its search for the names a typing
# slip from an unbound one takes seconds), in build\repl, not the library,
# whose compiled files all go in the package.
$repl = Join-Path $BuildDir 'repl'
if (Test-Path $repl) { Remove-Item -Recurse -Force $repl }
New-Item -ItemType Directory $repl | Out-Null
Copy-Item (Join-Path $RepoRoot 'windows\repl\*.scm') $repl
$editor = ConvertTo-SchemeString (Join-Path $repl 'install.scm')
$source = ConvertTo-SchemeString (Join-Path $repl 'line-edit.scm')
Invoke-Program -Name 'all-band' -Exe $Exe -WorkDir $Lib `
  -Arguments '--library', $Lib, '--band', 'runtime.com', '--no-init-file' `
  -InputText "(begin (load-option 'compiler) (load-option 'sf) (cf $source) (load $editor) (disk-save `"all.com`"))"

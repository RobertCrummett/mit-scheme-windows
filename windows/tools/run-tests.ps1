# Run MIT Scheme's own tests (tests\check.scm) with the Windows build,
# after windows\build.cmd.  The tests are compiled in place, into files
# that git ignores; the output goes to build\tests-<toolchain>.log.
#
#   windows\tools\run-tests.ps1 [-Toolchain auto|msvc|mingw] [-Test runtime/test-string]
#
# Expected failures: 9 tests in runtime/test-process and
# runtime/test-syncproc run Unix commands (/bin/sh, cat) or wait for Unix
# signals.  With MinGW, also microcode/test-flonum-except and
# runtime/test-floenv: its math library does not raise every IEEE
# exception (see NOTES.md).
param(
  [ValidateSet('auto', 'msvc', 'mingw')] [string] $Toolchain = 'auto',
  [string] $Test = ''
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'toolchain.ps1')
$Toolchain = Resolve-Toolchain $Toolchain
$root = (Resolve-Path "$PSScriptRoot\..\..").Path
$build = Join-Path $root 'build'
$exe = Join-Path $build "$Toolchain\mit-scheme.exe"
$lib = Join-Path $build 'w32\lib'
foreach ($path in $exe, (Join-Path $lib 'all.com')) {
  if (-not (Test-Path $path)) { throw "$path is missing: run windows\build.cmd first" }
}

$log = Join-Path $build "tests-$Toolchain.log"
$inputFile = Join-Path $build 'tests-input.scm'
Set-Content -Encoding ascii $inputFile '(begin (load "check.scm") (%exit 0))'
$env:FAST = 'y'                 # shorter runs of the slow tests (unit-testing.scm)
if ($Test -ne '') { $env:TEST = $Test } else { Remove-Item Env:TEST -ErrorAction SilentlyContinue }
"running the tests with $exe (output: $log)"
$status = & (Join-Path $PSScriptRoot 'run.ps1') -Exe $exe -WorkDir (Join-Path $root 'tests') `
  -InputFile $inputFile -Timeout 3600 -OutFile $log `
  -- --library $lib --band all.com --no-init-file
Remove-Item $inputFile

$text = Get-Content $log
$passed = @($text | Where-Object { $_ -like 'PASSED: *' }).Count
$failed = @($text | Where-Object { $_ -like 'FAILED: *' })
"$passed test files passed, $($failed.Count) failed"
$failed
# Each failing test, with its assertion.
$text | Select-String -Pattern '^;\S.* failed \d+ sub-tests' -Context 0, 1 |
  ForEach-Object { '  ' + $_.Line.TrimStart(';'); '    ' + $_.Context.PostContext[0].Trim() }
$status | Select-Object -Last 1

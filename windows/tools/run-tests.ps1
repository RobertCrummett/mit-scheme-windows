# Run MIT Scheme's own tests (tests\check.scm) with the Windows build,
# after windows\build.cmd.  The tests are compiled in place, into files
# that git ignores; the output goes to build\logs\tests-<toolchain>.log.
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
. (Join-Path $PSScriptRoot 'common.ps1')
$Toolchain = Resolve-Toolchain $Toolchain
$exe = Join-Path $BuildDir "$Toolchain\mit-scheme.exe"
$lib = Join-Path $BuildDir 'lib'
foreach ($path in $exe, (Join-Path $lib 'all.com')) {
  if (-not (Test-Path $path)) { throw "$path is missing: run windows\build.cmd first" }
}

# FAST: shorter runs of the slow tests (tests\unit-testing.scm).  TEST:
# just that one.
$environment = @{ FAST = 'y' }
if ($Test) { $environment.TEST = $Test }
"running the tests with $exe"
Invoke-Program -Name "tests-$Toolchain" -Exe $exe -WorkDir (Join-Path $RepoRoot 'tests') `
  -Arguments '--library', $lib, '--band', 'all.com', '--no-init-file' `
  -Environment $environment -InputText '(load "check.scm")'

$text = Get-Content (Join-Path $LogDir "tests-$Toolchain.log")
$passed = @($text | Where-Object { $_ -like 'PASSED: *' }).Count
$failed = @($text | Where-Object { $_ -like 'FAILED: *' })
"$passed test files passed, $($failed.Count) failed"
$failed
# Each failing test, with its assertion.
$text | Select-String -Pattern '^;\S.* failed \d+ sub-tests' -Context 0, 1 |
  ForEach-Object { '  ' + $_.Line.TrimStart(';'); '    ' + $_.Context.PostContext[0].Trim() }

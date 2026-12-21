# Build the microcode, mit-scheme.exe, with CMake and Ninja in
# build\<toolchain>.  windows\build.cmd runs this first.
#
#   windows\tools\build.ps1 [-Toolchain auto|msvc|mingw] [-Clean] [-Check]
#
# -Check (MinGW only) builds with link-time optimization in
# build\mingw-check, which reports every function or variable whose
# declaration in one file disagrees with its definition in another: on
# 64-bit Windows, where long is 32 bits, such a mismatch is a real bug.
param(
  [ValidateSet('auto', 'msvc', 'mingw')] [string] $Toolchain = 'auto',
  [switch] $Clean,
  [switch] $Check
)
. (Join-Path $PSScriptRoot 'common.ps1')
$Toolchain = Resolve-Toolchain $Toolchain
if ($Check -and $Toolchain -ne 'mingw') { throw '-Check needs -Toolchain mingw (it uses GCC''s link-time checks).' }
$name = if ($Check) { 'mingw-check' } else { $Toolchain }
$dir = Join-Path $BuildDir $name
if ($Clean -and (Test-Path $dir)) { Remove-Item -Recurse -Force $dir }
if ($Toolchain -eq 'msvc') { Enter-MsvcEnvironment }
Assert-BuildTools
$cmake = (Get-Command cmake.exe).Source

$configured = Test-Path (Join-Path $dir 'build.ninja')
if (-not $configured) {
  $options = @('-S', (Join-Path $RepoRoot 'windows\microcode'), '-B', $dir, '-G', 'Ninja',
               '-DCMAKE_BUILD_TYPE=RelWithDebInfo')
  $options += if ($Toolchain -eq 'msvc') { '-DCMAKE_C_COMPILER=cl' } else { '-DCMAKE_C_COMPILER=gcc' }
  if ($Check) {
    $options += '-DCMAKE_C_FLAGS=-flto', '-DCMAKE_EXE_LINKER_FLAGS=-flto -Werror=lto-type-mismatch'
  }
  Invoke-Program -Name "$name-build" -Exe $cmake -Arguments $options | Out-Null
}
Invoke-Program -Name "$name-build" -Exe $cmake -Arguments '--build', $dir -Append:$(-not $configured)

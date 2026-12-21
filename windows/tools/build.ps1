# Build the microcode at Idle priority and summarize the result.
#   windows\tools\build.ps1 [-Toolchain auto|msvc|mingw] [-Clean] [-Check] [-Show N]
# auto (the default) is Visual Studio's compiler if it is installed, else
# MinGW-w64 GCC on PATH (toolchain.ps1).
# -Check (MinGW) builds with link-time optimization in build\mingw-check,
# which reports every function or variable whose declaration in one file
# disagrees with its definition in another: on 64-bit Windows, where long
# is 32 bits, such a mismatch is a real bug.
param(
    [ValidateSet('auto', 'msvc', 'mingw')] [string]$Toolchain = 'auto',
    [switch]$Clean,
    [switch]$Check,
    [int]$Show = 25
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'toolchain.ps1')
$Toolchain = Resolve-Toolchain $Toolchain
$root = (Resolve-Path "$PSScriptRoot\..\..").Path
$name = if ($Check) { "$Toolchain-check" } else { $Toolchain }
$bdir = Join-Path $root "build\$name"
$log = Join-Path $root "build\$name-build.log"
if ($Clean -and (Test-Path $bdir)) { Remove-Item -Recurse -Force $bdir }
New-Item -ItemType Directory -Force (Split-Path $log) | Out-Null

# MSVC: the compiler's environment, from Visual Studio (msvc-env.ps1).
if ($Toolchain -eq 'msvc') { . (Join-Path $PSScriptRoot 'msvc-env.ps1') }
Assert-BuildTools

$configure = ''
if (-not (Test-Path (Join-Path $bdir 'build.ninja'))) {
    if ($Toolchain -eq 'mingw') {
        $extra = if ($Check) { "-DCMAKE_C_FLAGS=-flto `"-DCMAKE_EXE_LINKER_FLAGS=-flto -Werror=lto-type-mismatch`"" } else { '' }
        $configure = "cmake -S `"$root\windows\microcode`" -B `"$bdir`" -G Ninja -DCMAKE_C_COMPILER=gcc -DCMAKE_BUILD_TYPE=RelWithDebInfo $extra; "
    } else {
        $configure = "cmake -S `"$root\windows\microcode`" -B `"$bdir`" -G Ninja -DCMAKE_C_COMPILER=cl -DCMAKE_BUILD_TYPE=RelWithDebInfo; "
    }
}
$cmd = "& { $configure cmake --build `"$bdir`" -- -k 0 } *>&1 | Out-File -Encoding utf8 `"$log`""
$p = Start-Process powershell -ArgumentList @('-NoProfile', '-Command', $cmd) -PassThru -NoNewWindow
try { $p.PriorityClass = 'Idle' } catch {}
$p.WaitForExit()
$started = $p.StartTime

$lines = Get-Content $log
$errs = $lines | Where-Object { $_ -match '(error|Error)( [A-Z]+\d+)?:|lto-type-mismatch' }
$warns = $lines | Where-Object { $_ -match 'warning( C\d+)?:' }
"errors: $($errs.Count)   warnings: $($warns.Count)   (log: $log)"
"errors by file:"
$errs | ForEach-Object { if ($_ -match '([\w\-]+\.[ch])[:(]') { $Matches[1] } else { '(other)' } } |
    Group-Object | Sort-Object Count -Descending | Select-Object -First 30 |
    ForEach-Object { "  {0,4}  {1}" -f $_.Count, $_.Name }
"first errors:"
$errs | Select-Object -First $Show | ForEach-Object {
    $s = $_ -replace [regex]::Escape("$root\src\microcode\"), '' -replace [regex]::Escape(($root -replace '\\', '/') + '/src/microcode/'), ''
    "  " + $s.Substring(0, [Math]::Min(200, $s.Length))
}
$exe = Join-Path $bdir 'mit-scheme.exe'
if ($errs.Count -gt 0 -or -not (Test-Path $exe)) { throw "the microcode did not build (log: $log)" }
if ((Get-Item $exe).LastWriteTime -ge $started) { "built: $exe" }
else { "up to date: $exe" }

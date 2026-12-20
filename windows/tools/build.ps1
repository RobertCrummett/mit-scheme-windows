# Build the microcode at Idle priority and summarize the result.
#   windows\tools\build.ps1 [-Toolchain mingw|msvc] [-Clean] [-Show N]
param(
    [ValidateSet('mingw', 'msvc')] [string]$Toolchain = 'mingw',
    [switch]$Clean,
    [int]$Show = 25
)
$ErrorActionPreference = 'Stop'
$root = (Resolve-Path "$PSScriptRoot\..\..").Path
$bdir = Join-Path $root "build\$Toolchain"
$log = Join-Path $root "build\$Toolchain-build.log"
if ($Clean -and (Test-Path $bdir)) { Remove-Item -Recurse -Force $bdir }
New-Item -ItemType Directory -Force (Split-Path $log) | Out-Null

$configure = ''
if (-not (Test-Path (Join-Path $bdir 'build.ninja'))) {
    if ($Toolchain -eq 'mingw') {
        $configure = "cmake -S `"$root\windows\microcode`" -B `"$bdir`" -G Ninja -DCMAKE_C_COMPILER=gcc -DCMAKE_BUILD_TYPE=RelWithDebInfo; "
    } else {
        $configure = "cmake -S `"$root\windows\microcode`" -B `"$bdir`" -G Ninja -DCMAKE_C_COMPILER=cl -DCMAKE_BUILD_TYPE=RelWithDebInfo; "
    }
}
$cmd = "& { $configure cmake --build `"$bdir`" -- -k 0 } *>&1 | Out-File -Encoding utf8 `"$log`""
$p = Start-Process powershell -ArgumentList @('-NoProfile', '-Command', $cmd) -PassThru -NoNewWindow
try { $p.PriorityClass = 'Idle' } catch {}
$p.WaitForExit()

$lines = Get-Content $log
$errs = $lines | Where-Object { $_ -match '(error|Error)( C\d+)?:' }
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
if (Test-Path (Join-Path $bdir 'mit-scheme.exe')) { "built: $(Join-Path $bdir 'mit-scheme.exe')" }

# Run the native mit-scheme.exe for a test: idle priority, standard
# input from a file (or nothing), output captured, killed on timeout.
#
#   run.ps1 -Exe build\mingw\mit-scheme.exe -WorkDir build\w32\runtime `
#           -InputFile in.scm -Timeout 120 -- --fasl make.com
[CmdletBinding(PositionalBinding = $false)]
param(
  [Parameter(Mandatory)] [string] $Exe,
  [string] $WorkDir = (Get-Location).Path,
  [string] $InputFile = '',
  [int] $Timeout = 120,
  [Parameter(ValueFromRemainingArguments)] [string[]] $SchemeArgs = @()
)
$ErrorActionPreference = 'Stop'

$psi = New-Object System.Diagnostics.ProcessStartInfo
$psi.FileName = (Resolve-Path $Exe).Path
$psi.Arguments = ($SchemeArgs | ForEach-Object {
  if ($_ -match '[\s"]') { '"' + ($_ -replace '"', '\"') + '"' } else { $_ }
}) -join ' '
$psi.WorkingDirectory = (Resolve-Path $WorkDir).Path
$psi.UseShellExecute = $false
$psi.CreateNoWindow = $true
$psi.RedirectStandardInput = $true
$psi.RedirectStandardOutput = $true
$psi.RedirectStandardError = $true

$p = New-Object System.Diagnostics.Process
$p.StartInfo = $psi
[void]$p.Start()
try { $p.PriorityClass = 'Idle' } catch {}
# Tasks, not event handlers: PowerShell script blocks must not run on
# thread-pool threads.
$outTask = $p.StandardOutput.ReadToEndAsync()
$errTask = $p.StandardError.ReadToEndAsync()
if ($InputFile -ne '') {
  $p.StandardInput.Write([System.IO.File]::ReadAllText((Resolve-Path $InputFile).Path))
}
$p.StandardInput.Close()

$timedOut = -not $p.WaitForExit($Timeout * 1000)
if ($timedOut) {
  try { $p.Kill() } catch {}
  [void]$p.WaitForExit(5000)
}
[void]$outTask.Wait(5000)
[void]$errTask.Wait(5000)
$out = if ($outTask.IsCompleted) { $outTask.Result } else { '' }
$err = if ($errTask.IsCompleted) { $errTask.Result } else { '' }
Write-Output $out
if ($err.Length -gt 0) { Write-Output '--- stderr ---'; Write-Output $err }
if ($timedOut) { Write-Output "--- TIMED OUT after $Timeout s (pid $($p.Id) killed) ---" }
else { Write-Output "--- exit code $($p.ExitCode) ---" }

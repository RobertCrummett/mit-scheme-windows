# Run the native mit-scheme.exe for a test: idle priority, standard
# input from a file (or nothing), output captured, killed on timeout.
#
#   run.ps1 -Exe build\mingw\mit-scheme.exe -WorkDir build\w32\runtime `
#           -InputFile in.scm -Timeout 120 -- --fasl make.com
#
# With -OutFile, the output goes to that file as it comes (to follow a
# long run), and only the exit status is written to the pipeline.
[CmdletBinding(PositionalBinding = $false)]
param(
  [Parameter(Mandatory)] [string] $Exe,
  [string] $WorkDir = (Get-Location).Path,
  [string] $InputFile = '',
  [int] $Timeout = 120,
  [string] $OutFile = '',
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
$errTask = $p.StandardError.ReadToEndAsync()
if ($OutFile -eq '') { $outTask = $p.StandardOutput.ReadToEndAsync() }
if ($InputFile -ne '') {
  $p.StandardInput.Write([System.IO.File]::ReadAllText((Resolve-Path $InputFile).Path))
}
$p.StandardInput.Close()

$deadline = (Get-Date).AddSeconds($Timeout)
$timedOut = $false
if ($OutFile -ne '') {
  # Copy the output to the file in pieces as they come.
  $writer = New-Object System.IO.StreamWriter($OutFile, $false, (New-Object System.Text.UTF8Encoding($false)))
  $writer.AutoFlush = $true
  $buffer = New-Object char[] 8192
  $read = $p.StandardOutput.ReadAsync($buffer, 0, $buffer.Length)
  while ($true) {
    if ($read.Wait(500)) {
      if ($read.Result -le 0) { break }
      $writer.Write($buffer, 0, $read.Result)
      $read = $p.StandardOutput.ReadAsync($buffer, 0, $buffer.Length)
    }
    elseif ((Get-Date) -gt $deadline) { $timedOut = $true; break }
  }
  if ($timedOut) { try { $p.Kill() } catch {} }
  [void]$p.WaitForExit(5000)
}
else {
  $timedOut = -not $p.WaitForExit($Timeout * 1000)
  if ($timedOut) {
    try { $p.Kill() } catch {}
    [void]$p.WaitForExit(5000)
  }
  [void]$outTask.Wait(5000)
  $out = if ($outTask.IsCompleted) { $outTask.Result } else { '' }
  Write-Output $out
}
[void]$errTask.Wait(5000)
$err = if ($errTask.IsCompleted) { $errTask.Result } else { '' }
$status = @()
if ($err.Length -gt 0) { $status += '--- stderr ---'; $status += $err }
if ($timedOut) { $status += "--- TIMED OUT after $Timeout s (pid $($p.Id) killed) ---" }
else { $status += "--- exit code $($p.ExitCode) ---" }
if ($OutFile -ne '') { $status | ForEach-Object { $writer.WriteLine($_) }; $writer.Close() }
$status | Write-Output

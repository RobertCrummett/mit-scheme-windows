# Shared by the build and test scripts, which dot-source it:
#   - what the build is made from (versions, downloads);
#   - choosing and setting up the C compiler;
#   - Invoke-Program, which runs one step of the build with a log.
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'   # Invoke-WebRequest is slow with it

$RepoRoot = (Resolve-Path "$PSScriptRoot\..\..").Path
$BuildDir = Join-Path $RepoRoot 'build'
$LogDir = Join-Path $BuildDir 'logs'

# MIT's release for x86-64: its compiled Scheme code does not depend on
# the operating system, and its Unix band compiles what Windows needs
# besides (make-lib.ps1).  scmutils is compiled from source.
$MitVersion = '12.1'
$Downloads = @(
  @{ File = "mit-scheme-$MitVersion-x86-64.tar.gz"
     Url = "https://ftp.gnu.org/gnu/mit-scheme/stable.pkg/$MitVersion/mit-scheme-$MitVersion-x86-64.tar.gz"
     Sha256 = '8cfbb21b0e753ab8874084522e4acfec7cadf83e516098e4ab788368b748ae0c' },
  @{ File = 'scmutils-src-20230902.tar.gz'
     Url = 'https://groups.csail.mit.edu/mac/users/gjs/6946/mechanics-system-installation/native-code/scmutils-src-20230902.tar.gz'
     Sha256 = 'f7fb213b1a0ac09e2e0d31e6bd7aa17a6832dd6f865029a8a859b97b5b775b43' }
)
$PackageName = "mit-scheme-$MitVersion-windows-x86-64"

# Where this port's source is published.  The package's README names it,
# as the GPL asks.
$SourceUrl = 'https://github.com/RobertCrummett/mit-scheme-windows'

# Windows' own tar (bsdtar): a GNU tar found first on PATH, as in Git Bash
# or MSYS2, takes C:\... for a remote host and cannot write zip files.
$Tar = Join-Path $env:SystemRoot 'System32\tar.exe'

# The C compiler: -Toolchain auto is Visual Studio's when it is installed
# (its math library raises the IEEE exceptions MinGW's does not), else
# MinGW-w64 GCC on PATH.
function Find-VisualStudio {
  $vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
  if (-not (Test-Path $vswhere)) { return $null }
  & $vswhere -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
}

function Resolve-Toolchain([string] $Toolchain) {
  if ($Toolchain -ne 'auto') { return $Toolchain }
  if ((Get-Command cl.exe -ErrorAction SilentlyContinue) -or (Find-VisualStudio)) { return 'msvc' }
  if (Get-Command gcc.exe -ErrorAction SilentlyContinue) { return 'mingw' }
  throw ("No C compiler found.  Install Visual Studio or its Build Tools (free), " +
         "with the workload 'Desktop development with C++'; or MinGW-w64 GCC with " +
         "CMake and Ninja on PATH (for example Strawberry Perl, which has all three).")
}

# Visual Studio's compiler environment (cl, ml64, link, and its CMake and
# Ninja), from its vcvars64.bat, in this PowerShell process.
function Enter-MsvcEnvironment {
  if ($env:VSCMD_ARG_TGT_ARCH) {
    if ($env:VSCMD_ARG_TGT_ARCH -eq 'x64') { return }
    throw "This developer prompt targets $($env:VSCMD_ARG_TGT_ARCH); use an x64 one, or an ordinary prompt."
  }
  $vs = Find-VisualStudio
  if (-not $vs) { throw 'Visual Studio with the C++ x64 tools ("Desktop development with C++") was not found.' }
  $vcvars = Join-Path $vs 'VC\Auxiliary\Build\vcvars64.bat'
  # vcvars64.bat runs vswhere by name; /d skips cmd's AutoRun commands.
  $env:PATH = (Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer') + ";$env:PATH"
  cmd /d /c "`"$vcvars`" >nul 2>nul && set" | ForEach-Object {
    if ($_ -match '^([^=]+)=(.*)$') { Set-Item -Path "env:$($Matches[1])" -Value $Matches[2] }
  }
  if ($env:VSCMD_ARG_TGT_ARCH -ne 'x64') { throw "$vcvars did not set up the x64 compiler." }
}

function Assert-BuildTools {
  foreach ($tool in 'cmake', 'ninja') {
    if (-not (Get-Command "$tool.exe" -ErrorAction SilentlyContinue)) {
      throw "$tool was not found on PATH.  Visual Studio has it (component 'C++ CMake tools for Windows'); with MinGW, install it next to GCC."
    }
  }
}

# One argument for a Windows command line, quoted as the C runtime
# expects: backslashes are doubled only before a quote and at the end.
function ConvertTo-Argument([string] $a) {
  if ($a -ne '' -and $a -notmatch '[\s"]') { return $a }
  '"' + ($a -replace '(\\*)"', '$1$1\"' -replace '(\\+)$', '$1$1') + '"'
}

# Run a program for one step of the build: standard input from -InputText
# (UTF-8), output to the log file as it comes.  If the program fails, or
# runs longer than an hour, show the end of the log and throw.  (Scheme,
# at the end of its input, exits with code 14 if an error left it in an
# error REPL, else 0.)
function Invoke-Program {
  param(
    [Parameter(Mandatory)] [string] $Name,
    [Parameter(Mandatory)] [string] $Exe,
    [string[]] $Arguments = @(),
    [string] $WorkDir = (Get-Location).Path,
    [string] $InputText = '',
    [hashtable] $Environment = @{},
    [switch] $Append
  )
  New-Item -ItemType Directory -Force $LogDir | Out-Null
  $log = Join-Path $LogDir "$Name.log"
  $utf8 = New-Object Text.UTF8Encoding $false
  $psi = New-Object Diagnostics.ProcessStartInfo
  $psi.FileName = $Exe
  $psi.Arguments = ($Arguments | ForEach-Object { ConvertTo-Argument $_ }) -join ' '
  $psi.WorkingDirectory = $WorkDir
  $psi.UseShellExecute = $false
  $psi.RedirectStandardInput = $true
  $psi.RedirectStandardOutput = $true
  $psi.RedirectStandardError = $true
  $psi.StandardOutputEncoding = $utf8
  $psi.StandardErrorEncoding = $utf8
  foreach ($key in $Environment.Keys) { $psi.EnvironmentVariables[$key] = $Environment[$key] }
  # .NET writes the console input encoding's byte-order mark, if it has
  # one (code page 65001), on the child's standard input as it starts it.
  $consoleInput = [Console]::InputEncoding
  if ($consoleInput.GetPreamble().Length -gt 0) {
    try { [Console]::InputEncoding = $utf8 } catch {}
  }
  try { $p = [Diagnostics.Process]::Start($psi) }
  finally {
    if ([Console]::InputEncoding -ne $consoleInput) { try { [Console]::InputEncoding = $consoleInput } catch {} }
  }
  # A task, not an event handler: PowerShell script blocks must not run
  # on thread-pool threads.
  $errTask = $p.StandardError.ReadToEndAsync()
  # Ended with a newline, as a typed line would be.
  $bytes = $utf8.GetBytes($InputText.TrimEnd() + "`n")
  $p.StandardInput.BaseStream.Write($bytes, 0, $bytes.Length)
  $p.StandardInput.BaseStream.Close()

  $writer = New-Object IO.StreamWriter($log, [bool] $Append, $utf8)
  $writer.AutoFlush = $true
  $deadline = (Get-Date).AddHours(1)
  $buffer = New-Object char[] 8192
  $read = $p.StandardOutput.ReadAsync($buffer, 0, $buffer.Length)
  $timedOut = $false
  while ($true) {
    if ($read.Wait(500)) {
      if ($read.Result -le 0) { break }
      $writer.Write($buffer, 0, $read.Result)
      $read = $p.StandardOutput.ReadAsync($buffer, 0, $buffer.Length)
    } elseif ((Get-Date) -gt $deadline) {
      $timedOut = $true
      try { $p.Kill() } catch {}
      break
    }
  }
  [void] $p.WaitForExit(10000)
  if ($errTask.Wait(5000) -and $errTask.Result) { $writer.Write($errTask.Result) }
  $writer.Close()

  $problem = if ($timedOut) { 'took longer than an hour' }
             elseif ($p.ExitCode -ne 0) { "failed (exit code $($p.ExitCode))" }
  if ($problem) {
    Get-Content $log -Tail 30 | ForEach-Object { "  | $_" } | Write-Host
    throw "$Name $problem; the log is $log"
  }
  "$Name`: ok  (log: $log)"
}

# A path as the Unix runtime sees it: X:\a\b becomes /a/b, which Windows
# takes as being on the current drive (make-lib.ps1).
function ConvertTo-UnixStylePath([string] $Path) {
  $full = [IO.Path]::GetFullPath($Path)
  if ($full -notmatch '^[A-Za-z]:\\') { throw "not a path on a drive: $full" }
  return ($full.Substring(2) -replace '\\', '/')
}

# A Scheme string literal, for a file name: a character outside ASCII is
# written as an escape.  The Windows runtime codes file names as UTF-8
# for the microcode; MIT's Unix band (make-lib.ps1) hands it a string's
# characters as bytes, so for it (-Utf8Bytes) each byte of the name's
# UTF-8 is a character.
function ConvertTo-SchemeString([string] $s, [switch] $Utf8Bytes) {
  $codes = if ($Utf8Bytes) { [Text.Encoding]::UTF8.GetBytes($s) }
           else { for ($i = 0; $i -lt $s.Length; $i++) {
                    [char]::ConvertToUtf32($s, $i)
                    if ([char]::IsHighSurrogate($s[$i])) { $i++ } } }
  $chars = foreach ($c in $codes) {
    if ($c -eq 0x5C -or $c -eq 0x22) { '\' + [char]$c }
    elseif ($c -lt 0x80) { [string][char]$c }
    else { '\x{0:x};' -f $c }
  }
  '"' + (-join $chars) + '"'
}

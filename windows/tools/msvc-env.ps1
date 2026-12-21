# Dot-source to set up the Microsoft C toolchain (cl, ml64, link) in this
# PowerShell process, from Visual Studio's own vcvars64.bat, found with
# vswhere.  Does nothing in a developer prompt, where cl is already found.
if (-not (Get-Command cl.exe -ErrorAction SilentlyContinue)) {
    $vsInstaller = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer'
    $vswhere = Join-Path $vsInstaller 'vswhere.exe'
    $vs = if (Test-Path $vswhere) {
        & $vswhere -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
    }
    if (-not $vs) { throw 'MSVC: no Visual Studio with the C++ x64 tools ("Desktop development with C++") found' }
    $vcvars = Join-Path $vs 'VC\Auxiliary\Build\vcvars64.bat'
    # vcvars64.bat runs vswhere itself, by name.
    $env:PATH = "$vsInstaller;$env:PATH"
    cmd /c "`"$vcvars`" >nul 2>nul && set" | ForEach-Object {
        if ($_ -match '^([^=]+)=(.*)$') { Set-Item -Path "env:$($Matches[1])" -Value $Matches[2] }
    }
    if (-not (Get-Command cl.exe -ErrorAction SilentlyContinue)) { throw "MSVC: $vcvars did not set up cl.exe" }
}

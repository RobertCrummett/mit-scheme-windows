# Dot-source for Resolve-Toolchain, which turns -Toolchain auto into the
# C compiler to use:
#   msvc   Visual Studio's (with "Desktop development with C++"), found
#          with vswhere or already set up in a developer prompt.  Preferred:
#          its math library raises IEEE exceptions where MinGW's does not.
#   mingw  MinGW-w64 GCC on PATH (w64devkit, Strawberry Perl, MSYS2, ...).
# Both need CMake and Ninja too, which Visual Studio has.
function Resolve-Toolchain([string]$Toolchain) {
    if ($Toolchain -ne 'auto') { return $Toolchain }
    if (Get-Command cl.exe -ErrorAction SilentlyContinue) { return 'msvc' }
    $vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
    if (Test-Path $vswhere) {
        $vs = & $vswhere -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
        if ($vs) { return 'msvc' }
    }
    if (Get-Command gcc.exe -ErrorAction SilentlyContinue) { return 'mingw' }
    throw ("No C compiler found.  Install either Visual Studio (the free Community " +
           "edition, with the workload 'Desktop development with C++'), or MinGW-w64 " +
           "GCC with CMake and Ninja on PATH (for example w64devkit or Strawberry Perl).")
}

# CMake and Ninja must be found (after msvc-env.ps1 for MSVC).
function Assert-BuildTools {
    foreach ($tool in 'cmake', 'ninja') {
        if (-not (Get-Command "$tool.exe" -ErrorAction SilentlyContinue)) {
            throw "$tool was not found on PATH.  Visual Studio includes it (component 'C++ CMake tools for Windows'); with MinGW, install it alongside GCC."
        }
    }
}

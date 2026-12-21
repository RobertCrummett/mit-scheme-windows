# Build MIT/GNU Scheme 12.1 and scmutils for Windows, from source, and
# package them: windows\build.cmd runs this.
#
#   build.cmd [-Toolchain auto|msvc|mingw] [-NoMechanics] [-NoZip]
#
# Needs a C compiler: Visual Studio (Community will do, with "Desktop
# development with C++"), which is used if it is installed, or MinGW-w64
# GCC with CMake and Ninja on PATH (toolchain.ps1).  Everything else is
# downloaded once into build\downloads and checked:
#   - MIT/GNU Scheme 12.1 for x86-64, whose compiled Scheme code this
#     build uses (it does not depend on the operating system), and whose
#     Unix band compiles what Windows needs besides (make-lib.ps1);
#   - scmutils, the library of "Structure and Interpretation of
#     Classical Mechanics", from MIT.
# The result is build\dist\<name>\, which runs from wherever it is
# copied, and build\dist\<name>.zip.
param(
  [ValidateSet('auto', 'msvc', 'mingw')] [string] $Toolchain = 'auto',
  [switch] $NoMechanics,
  [switch] $NoZip
)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'   # Invoke-WebRequest is slow with it
$root = (Resolve-Path "$PSScriptRoot\..\..").Path
$tools = $PSScriptRoot
$build = Join-Path $root 'build'
$downloads = Join-Path $build 'downloads'
$name = 'mit-scheme-12.1-windows-x86-64'
. (Join-Path $tools 'toolchain.ps1')
$Toolchain = Resolve-Toolchain $Toolchain

$sources = @(
  @{ File = 'mit-scheme-12.1-x86-64.tar.gz'
     Url = 'https://ftp.gnu.org/gnu/mit-scheme/stable.pkg/12.1/mit-scheme-12.1-x86-64.tar.gz'
     Sha256 = '8cfbb21b0e753ab8874084522e4acfec7cadf83e516098e4ab788368b748ae0c' },
  @{ File = 'scmutils-src-20230902.tar.gz'
     Url = 'https://groups.csail.mit.edu/mac/users/gjs/6946/mechanics-system-installation/native-code/scmutils-src-20230902.tar.gz'
     Sha256 = 'f7fb213b1a0ac09e2e0d31e6bd7aa17a6832dd6f865029a8a859b97b5b775b43' }
)

function Step($text) { ''; "== $text" }

function Get-Source($source) {
  $path = Join-Path $downloads $source.File
  if (-not (Test-Path $path)) {
    Write-Host "downloading $($source.Url)"
    New-Item -ItemType Directory -Force $downloads | Out-Null
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    Invoke-WebRequest -UseBasicParsing -Uri $source.Url -OutFile "$path.part"
    Move-Item -Force "$path.part" $path
  }
  $hash = (Get-FileHash -Algorithm SHA256 $path).Hash.ToLower()
  if ($hash -ne $source.Sha256) {
    throw "$path is not the expected file (SHA-256 $hash); delete it to download it again"
  }
  return $path
}

Step "microcode ($Toolchain)"
& (Join-Path $tools 'build.ps1') -Toolchain $Toolchain
$exe = Join-Path $build "$Toolchain\mit-scheme.exe"

Step 'sources'
$mitTarball = Get-Source $sources[0]
"$($mitTarball): ok"
if (-not $NoMechanics) {
  $scmTarball = Get-Source $sources[1]
  "$($scmTarball): ok"
  $scmutils = Join-Path $downloads 'src\scmutils-src-20230902'
  if (-not (Test-Path (Join-Path $scmutils 'load.scm'))) {
    New-Item -ItemType Directory -Force (Join-Path $downloads 'src') | Out-Null
    & tar.exe -xzf $scmTarball -C (Join-Path $downloads 'src')
    if ($LASTEXITCODE -ne 0) { throw "could not unpack $scmTarball" }
  }
}

$lib = Join-Path $build 'w32\lib'
Step 'library'
& (Join-Path $tools 'make-lib.ps1') -Tarball $mitTarball -Exe $exe -Out $lib
Step 'bands'
& (Join-Path $tools 'make-bands.ps1') -Exe $exe -Lib $lib
if (-not $NoMechanics) {
  Step 'scmutils'
  & (Join-Path $tools 'make-mechanics.ps1') -Exe $exe -Lib $lib -Scmutils $scmutils
}

# The package: the program (also as mechanics.exe, which starts
# scmutils), and the library as an installation has it: compiled code,
# debugging information and package descriptions, without the sources
# and intermediate files.
Step 'package'
$dist = Join-Path $build "dist\$name"
if (Test-Path $dist) { Remove-Item -Recurse -Force $dist }
New-Item -ItemType Directory -Force (Join-Path $dist 'lib') | Out-Null
Copy-Item $exe $dist
if (-not $NoMechanics) { Copy-Item $exe (Join-Path $dist 'mechanics.exe') }
foreach ($band in 'all.com', 'mechanics.com') {
  $b = Join-Path $lib $band
  if (Test-Path $b) { Copy-Item $b (Join-Path $dist 'lib') }
}
Copy-Item (Join-Path $lib 'optiondb.scm') (Join-Path $dist 'lib')
$keep = '*.com', '*.bci', '*-w32.pkd', '*.comld', '*.bcild', 'optiondb.scm'
Get-ChildItem -Directory $lib | Where-Object { $_.Name -notin 'scmutils', 'tmp' } | ForEach-Object {
  $from = $_.FullName
  Get-ChildItem -Recurse -File -Path $from -Include $keep | ForEach-Object {
    $to = Join-Path (Join-Path $dist 'lib') ($_.FullName.Substring($lib.Length + 1))
    New-Item -ItemType Directory -Force (Split-Path $to) | Out-Null
    Copy-Item $_.FullName $to
  }
}
Copy-Item (Join-Path $root 'windows\dist\README.txt') $dist
Copy-Item (Join-Path $root 'src\COPYING') (Join-Path $dist 'COPYING.txt')
if (-not $NoMechanics) {
  Copy-Item (Join-Path $scmutils 'COPYING') (Join-Path $dist 'COPYING-scmutils.txt')
}
$size = (Get-ChildItem -Recurse -File $dist | Measure-Object -Sum Length).Sum
'{0}  ({1:N0} MB)' -f $dist, ($size / 1MB)

if (-not $NoZip) {
  $zip = "$dist.zip"
  if (Test-Path $zip) { Remove-Item -Force $zip }
  # Windows' tar writes zip files (-a picks the format by the name).
  & tar.exe -a -c -f $zip -C (Split-Path $dist) $name
  if ($LASTEXITCODE -ne 0) { throw "could not make $zip" }
  '{0}  ({1:N0} MB)' -f $zip, ((Get-Item $zip).Length / 1MB)
}

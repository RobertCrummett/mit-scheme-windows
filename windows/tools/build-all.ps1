# Build MIT/GNU Scheme and scmutils for Windows, from source, and package
# them.  windows\build.cmd runs this:
#
#   build.cmd [-Toolchain auto|msvc|mingw]
#
# Needs a C compiler (common.ps1, Resolve-Toolchain).  MIT's x86-64
# release and scmutils are downloaded once into build\downloads and
# checked; with them there, the build needs no internet connection.
# The steps, each a script in this folder:
#   build-microcode.ps1 the microcode, mit-scheme.exe
#   make-lib.ps1        the library: the release's compiled code, and the
#                       Windows runtime files compiled by its Unix band
#   make-bands.ps1      runtime.com and all.com
#   make-mechanics.ps1  mechanics.com, the scmutils band
# Then the package: build\dist\<name>\, which runs from wherever it is
# copied, and build\dist\<name>.zip.  Logs are in build\logs.
param(
  [ValidateSet('auto', 'msvc', 'mingw')] [string] $Toolchain = 'auto'
)
. (Join-Path $PSScriptRoot 'common.ps1')
$Toolchain = Resolve-Toolchain $Toolchain
$downloadDir = Join-Path $BuildDir 'downloads'
$sources = Join-Path $BuildDir 'sources'

function Step($text) { ''; "== $text" }

# One of $Downloads in build\downloads, fetched if it is not there yet,
# and checked.
function Get-Download($download) {
  $path = Join-Path $downloadDir $download.File
  if (-not (Test-Path $path)) {
    Write-Host "downloading $($download.Url)"
    New-Item -ItemType Directory -Force $downloadDir | Out-Null
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    try { Invoke-WebRequest -UseBasicParsing -Uri $download.Url -OutFile "$path.part" }
    catch {
      Remove-Item -Force -ErrorAction SilentlyContinue "$path.part"
      throw ("could not download $($download.Url): $($_.Exception.Message)`n" +
             "To build without the internet, put that file in $downloadDir.")
    }
    Move-Item -Force "$path.part" $path
  }
  $hash = (Get-FileHash -Algorithm SHA256 $path).Hash.ToLower()
  if ($hash -ne $download.Sha256) {
    throw "$path is not the expected file (SHA-256 $hash); delete it to download it again"
  }
  return $path
}

# Unpack a tarball into build\sources, without its symbolic links:
# Windows' tar can make them only with privileges.  -Links names the
# links to make as copies of their targets instead.  A marker file,
# written last, says it is done; an interrupted unpack is done again.
function Expand-Download([string] $tarball, [string] $done, [string[]] $links = @()) {
  $marker = Join-Path $sources ((Split-Path -Leaf $tarball) + '.unpacked')
  if (Test-Path $marker) { return }
  "unpacking $tarball"
  New-Item -ItemType Directory -Force $sources | Out-Null
  $listing = & $Tar -tvzf $tarball
  if ($LASTEXITCODE -ne 0) { throw "could not read $tarball" }
  $all = @($listing | Where-Object { $_ -like 'l*' } | ForEach-Object {
    $name, $target = (($_ -split '\s+', 9)[8]) -split ' -> ', 2
    [pscustomobject]@{ Name = $name; Target = $target }
  })
  $exclude = Join-Path $sources 'links.txt'
  [IO.File]::WriteAllText($exclude, (($all | ForEach-Object { $_.Name + "`n" }) -join ''))
  & $Tar -xzf $tarball -C $sources -X $exclude
  if ($LASTEXITCODE -ne 0) { throw "could not unpack $tarball" }
  Remove-Item $exclude
  # In order: a link may point through another (compiler/make.com ->
  # machine/make.com).
  foreach ($name in $links) {
    $link = $all | Where-Object { $_.Name -eq $name }
    if (-not $link) { throw "$tarball has no link $name" }
    $path = Join-Path $sources $name
    if (Test-Path $path) { Remove-Item -Recurse -Force $path }
    Copy-Item -Recurse (Join-Path (Split-Path $path) $link.Target) $path
  }
  if (-not (Test-Path (Join-Path $sources $done))) { throw "unpacking $tarball failed: no $done" }
  New-Item -ItemType File $marker | Out-Null
}

Step "microcode ($Toolchain)"
& (Join-Path $PSScriptRoot 'build-microcode.ps1') -Toolchain $Toolchain
$exe = Join-Path $BuildDir "$Toolchain\mit-scheme.exe"

Step 'sources'
$mitTarball = Get-Download $Downloads[0]
$scmTarball = Get-Download $Downloads[1]
$release = "mit-scheme-$MitVersion\src"
Expand-Download $mitTarball "$release\lib\all.com" @(
  'machine', 'compiler.sf', 'compiler.cbf', 'compiler.pkg', 'make.bin', 'make.com' |
    ForEach-Object { "mit-scheme-$MitVersion/src/compiler/$_" })
$scmutils = [IO.Path]::GetFileNameWithoutExtension([IO.Path]::GetFileNameWithoutExtension($scmTarball))
Expand-Download $scmTarball "$scmutils\load.scm"
'ok'

$lib = Join-Path $BuildDir 'lib'
Step 'library'
& (Join-Path $PSScriptRoot 'make-lib.ps1') -Release (Join-Path $sources $release) -Exe $exe -Lib $lib
Step 'bands'
& (Join-Path $PSScriptRoot 'make-bands.ps1') -Exe $exe -Lib $lib
Step 'scmutils'
& (Join-Path $PSScriptRoot 'make-mechanics.ps1') -Scmutils (Join-Path $sources $scmutils) -Exe $exe -Lib $lib

# The package: the program (also as mechanics.exe, whose name makes it
# start scmutils), and the library as an installation has it: compiled
# code, debugging information and package descriptions, without the
# sources and intermediate files; but scmutils (in mechanics.com) as its
# sources, for (source 'name).
Step 'package'
$dist = Join-Path $BuildDir "dist\$PackageName"
if (Test-Path $dist) { Remove-Item -Recurse -Force $dist }
New-Item -ItemType Directory -Force (Join-Path $dist 'lib') | Out-Null
Copy-Item $exe $dist
Copy-Item $exe (Join-Path $dist 'mechanics.exe')
foreach ($file in 'all.com', 'mechanics.com', 'optiondb.scm') {
  Copy-Item (Join-Path $lib $file) (Join-Path $dist 'lib')
}
$keep = '*.com', '*.bci', '*-w32.pkd', '*.comld', '*.bcild'
Get-ChildItem -Directory $lib | ForEach-Object {
  $include = if ($_.Name -eq 'scmutils') { '*.scm' } else { $keep }
  Get-ChildItem -Recurse -File -Path $_.FullName -Include $include | ForEach-Object {
    $to = Join-Path (Join-Path $dist 'lib') ($_.FullName.Substring($lib.Length + 1))
    New-Item -ItemType Directory -Force (Split-Path $to) | Out-Null
    Copy-Item $_.FullName $to
  }
}
# The README says where the source of this build is, as the GPL asks.
$commit = try { & git -C $RepoRoot describe --always --dirty } catch { $null }
if (-not $commit) { $commit = 'unknown' }
$source = if ($SourceUrl) { "$SourceUrl (commit $commit)" }
          else { "this port's repository (commit $commit)" }
if (-not $SourceUrl) { Write-Warning 'common.ps1 sets no $SourceUrl: set it before publishing a release.' }
$readme = [IO.File]::ReadAllText((Join-Path $RepoRoot 'windows\dist\README.txt')).Replace('@SOURCE@', $source)
[IO.File]::WriteAllText((Join-Path $dist 'README.txt'), $readme)
Copy-Item (Join-Path $RepoRoot 'src\COPYING') (Join-Path $dist 'COPYING.txt')
Copy-Item (Join-Path $sources "$scmutils\COPYING") (Join-Path $dist 'COPYING-scmutils.txt')
$size = (Get-ChildItem -Recurse -File $dist | Measure-Object -Sum Length).Sum
'{0}  ({1:N0} MB)' -f $dist, ($size / 1MB)

$zip = "$dist.zip"
if (Test-Path $zip) { Remove-Item -Force $zip }
# Windows' tar writes zip files (-a picks the format by the name).
& $Tar -a -c -f $zip -C (Split-Path $dist) $PackageName
if ($LASTEXITCODE -ne 0) { throw "could not make $zip" }
'{0}  ({1:N0} MB)' -f $zip, ((Get-Item $zip).Length / 1MB)

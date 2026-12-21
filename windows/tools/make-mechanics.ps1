# Make mechanics.com, the scmutils band for SICM, in a library directory
# that has all.com (make-bands.ps1).  build-all.ps1 runs it:
#
#   make-mechanics.ps1 -Scmutils build\sources\scmutils-src-20230902
#                      -Exe build\msvc\mit-scheme.exe -Lib build\lib
#
# The scmutils sources (MIT's scmutils-src tarball, unpacked) are copied
# to <lib>\scmutils, where:
#   - the two files that are symbolic links in MIT's tree, and so are
#     missing from its tarballs, are made: kernel\ghelper.scm is
#     ghelper-pro.scm and solve\solve.scm is nnsolve.scm (the same choice
#     as MIT's own band, whose definitions show it);
#   - the files in windows\scmutils replace their originals;
#   - scmutils is compiled with its own compile.scm, and loaded as its
#     load.scm does but without the Edwin and X11 options, which this
#     build does not have; then windows\scmutils\windows.scm (settings for
#     Windows) is loaded, and the band saved.
param(
  [Parameter(Mandatory)] [string] $Scmutils,
  [Parameter(Mandatory)] [string] $Exe,
  [Parameter(Mandatory)] [string] $Lib
)
. (Join-Path $PSScriptRoot 'common.ps1')
$Exe = (Resolve-Path $Exe).Path
$Lib = (Resolve-Path $Lib).Path
$Scmutils = (Resolve-Path $Scmutils).Path
$overlay = Join-Path $RepoRoot 'windows\scmutils'
$dest = Join-Path $Lib 'scmutils'

# The originals the files in windows\scmutils were made from.  If a new
# scmutils changes one, merge its changes into our copy and update the
# hash here.
$originals = @{
  'kernel\custom-repl.scm' = '81f73f6eec0e7d8fb557c4079a2238a904b6fb2f74fbd2bccf2db0e046f0cd0d'
}
foreach ($file in $originals.Keys) {
  $hash = (Get-FileHash -Algorithm SHA256 (Join-Path $Scmutils $file)).Hash.ToLower()
  if ($hash -ne $originals[$file]) {
    throw "scmutils' $file is not the one windows\scmutils\$file was made from; merge its changes"
  }
}

if (Test-Path $dest) { Remove-Item -Recurse -Force $dest }
Copy-Item -Recurse $Scmutils $dest
foreach ($link in @(@('kernel\ghelper.scm', 'ghelper-pro.scm'),
                    @('solve\solve.scm', 'nnsolve.scm'))) {
  $to = Join-Path $dest $link[0]
  if (-not (Test-Path $to)) { Copy-Item (Join-Path (Split-Path $to) $link[1]) $to }
}
Get-ChildItem -Recurse -File $overlay -Filter *.scm | ForEach-Object {
  Copy-Item -Force $_.FullName (Join-Path $dest $_.FullName.Substring($overlay.Length + 1))
}

# An error leaves Scheme in its error REPL, which exits with code 14 at
# the end of the input.
$schemeArgs = '--library', $Lib, '--band', 'all.com', '--batch-mode', '--no-init-file'
Invoke-Program -Name 'scmutils-compile' -Exe $Exe -WorkDir $dest -Arguments $schemeArgs `
  -InputText '(load "compile")'
$band = ConvertTo-SchemeString (Join-Path $Lib 'mechanics.com')
Invoke-Program -Name 'mechanics-band' -Exe $Exe -WorkDir $dest -Arguments $schemeArgs -InputText @"
(begin
  (let ((load-option*
         (let ((load-option load-option))
           (lambda (name #!optional no-error?)
             (if (not (memq name '(edwin x11 x11-screen)))
                 (load-option name no-error?))))))
    (fluid-let ((load-option load-option*))
      (load "load")))
  (load "windows" user-generic-environment)
  (disk-save $band))
"@

@echo off
rem Build MIT/GNU Scheme and scmutils for Windows; see tools\build-all.ps1.
rem   build.cmd [-Toolchain mingw^|msvc] [-NoMechanics] [-NoZip]
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0tools\build-all.ps1" %*
exit /b %ERRORLEVEL%

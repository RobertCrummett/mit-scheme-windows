@echo off
rem build.cmd [msvc or mingw] [target]: build in build\msvc or build\mingw.
rem Targets: smoke, check (MIT's tests), bench, package (the zip).  Default: msvc, all.
setlocal
set preset=%~1
if "%preset%"=="" set preset=msvc
set target=
if not "%~2"=="" set target=--target %~2
rem Visual Studio's compiler, CMake and Ninja, unless this is already its prompt.
if not "%preset%"=="msvc" goto build
where cl >nul 2>nul && goto build
set "PATH=%PATH%;%ProgramFiles(x86)%\Microsoft Visual Studio\Installer"
for /f "usebackq delims=" %%i in (`vswhere -latest -products * -property installationPath`) do call "%%i\VC\Auxiliary\Build\vcvars64.bat" >nul
:build
cmake --preset %preset% && cmake --build --preset %preset% %target%

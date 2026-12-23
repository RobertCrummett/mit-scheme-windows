@echo off
rem build.cmd [msvc or mingw] [target]: build in build\msvc or build\mingw.
rem Targets: smoke, check (MIT's tests), bench, package (the zip).  Default: msvc, all.
setlocal
rem From any folder: the build is in this one's build folder.
cd /d "%~dp0"
set preset=%~1
if "%preset%"=="" set preset=msvc
set target=
if not "%~2"=="" set target=--target %~2
rem Visual Studio, if it is installed: for msvc its compiler, unless this
rem is already its prompt; and for both its CMake and Ninja, since an
rem older Ninja cannot build in a folder whose name has letters outside
rem the code page, such as Greek or Chinese ones.
set "PATH=%PATH%;%ProgramFiles(x86)%\Microsoft Visual Studio\Installer"
set vs=
for /f "usebackq delims=" %%i in (`vswhere -latest -products * -property installationPath 2^>nul`) do set "vs=%%i"
if not defined vs goto build
if not "%preset%"=="msvc" goto tools
where cl >nul 2>nul && goto tools
call "%vs%\VC\Auxiliary\Build\vcvars64.bat" >nul
:tools
set "tools=%vs%\Common7\IDE\CommonExtensions\Microsoft\CMake"
if exist "%tools%\Ninja\ninja.exe" set "PATH=%tools%\CMake\bin;%tools%\Ninja;%PATH%"
:build
rem Configure until it has succeeded once; then Ninja configures again by
rem itself when a CMake file changes.
if not exist "build\%preset%\build.ninja" (
  cmake --preset %preset% || exit /b 1
)
cmake --build --preset %preset% %target%

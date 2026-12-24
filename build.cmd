@echo off
rem build.cmd [msvc or mingw] [target]: build in build\msvc or build\mingw.
rem Targets: smoke, repl, editors, check (MIT's tests), bench, package (the zip).  Default: msvc, all.
setlocal
rem From any folder: the build is in this one's build folder (pushd, not
rem cd, for a network folder, \\server\share\...).
pushd "%~dp0" || exit /b 1
set "preset=%~1"
set "target=%~2"
rem A target alone, as in build.cmd smoke, is for msvc.
for %%t in (all smoke repl editors check bench package) do if /i "%~1"=="%%t" set "preset=msvc" & set "target=%%t"
if "%preset%"=="" set preset=msvc
if /i not "%preset%"=="msvc" if /i not "%preset%"=="mingw" goto unknown
rem Visual Studio, if it is installed: for msvc its compiler, unless this
rem is already its x64 prompt; and for both its CMake and Ninja, since an
rem older Ninja cannot build in a folder whose name has letters outside
rem the code page, such as Greek or Chinese ones.
set "PATH=%PATH%;%ProgramFiles(x86)%\Microsoft Visual Studio\Installer"
rem The latest with the C++ compiler, else the latest.
set vs=
set cpp=
for /f "usebackq delims=" %%i in (`vswhere -latest -products * -prerelease -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath 2^>nul`) do set "vs=%%i" & set cpp=1
if not defined vs for /f "usebackq delims=" %%i in (`vswhere -latest -products * -prerelease -property installationPath 2^>nul`) do set "vs=%%i"
if /i not "%preset%"=="msvc" goto tools
if /i "%VSCMD_ARG_TGT_ARCH%"=="x64" goto tools
if not defined vs goto novs
if not defined cpp goto nocpp
call "%vs%\VC\Auxiliary\Build\vcvars64.bat" >nul
:tools
set "tools=%vs%\Common7\IDE\CommonExtensions\Microsoft\CMake"
if defined vs if exist "%tools%\Ninja\ninja.exe" set "PATH=%tools%\CMake\bin;%tools%\Ninja;%PATH%"
if /i "%preset%"=="mingw" where gcc >nul 2>nul || goto nogcc
where cmake >nul 2>nul || goto nocmake
where ninja >nul 2>nul || goto noninja
set version=
for /f "tokens=3" %%v in ('cmake --version') do if not defined version set "version=%%v"
for /f "tokens=1,2 delims=.-" %%a in ("%version%") do set /a number=%%a*100+%%b
if %number% lss 321 goto oldcmake
rem One build at a time in a folder: the build holds build.lock open, and
rem Windows lets it go when the build ends, however it ends.
if not exist "build\%preset%" mkdir "build\%preset%" 2>nul
if not exist "build\%preset%" goto readonly
rem cl names the headers a file includes in the console's code page, and
rem Ninja reads them as UTF-8: so UTF-8 while building (or a second build
rem fails in a folder named in Greek or Chinese), and the code page back
rem after.
set cp=
for /f "tokens=2 delims=:." %%c in ('chcp') do set /a cp=%%c 2>nul
chcp 65001 >nul
set locked=
2>nul (9>"build\%preset%\build.lock" (set locked=1& call :build 2>&1))
set code=%errorlevel%
if defined cp chcp %cp% >nul
if not defined locked goto busy
exit /b %code%

:build
rem Configure until it has succeeded once; then Ninja configures again by
rem itself when a CMake file changes.
if not exist "build\%preset%\build.ninja" (
  cmake --preset %preset% || exit /b 1
)
if "%target%"=="" (cmake --build --preset %preset%) else (cmake --build --preset %preset% --target %target%)
exit /b

:readonly
echo build.cmd: cannot make %CD%\build\%preset%: build in a copy of this folder where you can write
exit /b 1
:busy
echo build.cmd: another build is running in build\%preset%: wait for it to finish
exit /b 1

:unknown
echo build.cmd: no toolchain %~1: use msvc or mingw, as in .\build.cmd mingw smoke
exit /b 1
:novs
echo build.cmd: Visual Studio was not found: install it, or its Build Tools, with "Desktop development with C++"; or use .\build.cmd mingw
exit /b 1
:nocpp
echo build.cmd: Visual Studio has no C++ compiler: add "Desktop development with C++" in the Visual Studio Installer, or use .\build.cmd mingw
exit /b 1
:nogcc
echo build.cmd: gcc is not on PATH: install MinGW-w64 (Strawberry Perl, MSYS2's mingw64 or w64devkit have it) and put its bin folder on PATH
exit /b 1
:nocmake
if defined vs (echo build.cmd: Visual Studio has no CMake: add "C++ CMake tools for Windows" in the Visual Studio Installer, or install CMake 3.21 or later) else (echo build.cmd: cmake is not on PATH: install CMake 3.21 or later, or Visual Studio)
exit /b 1
:noninja
if defined vs (echo build.cmd: Visual Studio has no Ninja: add "C++ CMake tools for Windows" in the Visual Studio Installer, or install Ninja) else (echo build.cmd: ninja is not on PATH: install Ninja, or Visual Studio)
exit /b 1
:oldcmake
echo build.cmd: CMake %version% is too old: install 3.21 or later, or Visual Studio
exit /b 1

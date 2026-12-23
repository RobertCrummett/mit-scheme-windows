# Checks made before project() (../CMakeLists.txt), for mistakes that
# would fail later with less clear messages.  The first one found is put
# in PREFLIGHT_ERROR, one line saying what to do.

# Inside the sources, the build's files would be mixed with them.
if(CMAKE_BINARY_DIR STREQUAL CMAKE_SOURCE_DIR)
  set(PREFLIGHT_ERROR "Build in a folder of its own: .\\build.cmd, or cmake -B build (first delete CMakeCache.txt and CMakeFiles here).")
  return()
endif()

# CMake takes a ; in a path for a list separator.
if(CMAKE_SOURCE_DIR MATCHES ";" OR CMAKE_BINARY_DIR MATCHES ";")
  set(PREFLIGHT_ERROR "CMake cannot build in a folder whose path has a ; in it: rename or move it.")
  return()
endif()

# Long paths: the build's files go up to about 100 characters deeper than
# its folder, the sources 70 deeper than theirs, and past Windows' 260 the
# tools fail (Ninja 1.12 did here even with long paths enabled).
string(LENGTH "${CMAKE_BINARY_DIR}" length)
if(length GREATER 150)
  set(PREFLIGHT_ERROR "The build folder's path is ${length} characters long, too long for Windows' tools: clone into a shorter folder (such as C:\\src\\mit-scheme), or build in one of at most 150 characters.")
  return()
endif()
string(LENGTH "${CMAKE_SOURCE_DIR}" length)
if(length GREATER 180)
  set(PREFLIGHT_ERROR "This folder's path is ${length} characters long, too long for Windows' tools: clone into a shorter folder (such as C:\\src\\mit-scheme), of at most 180 characters.")
  return()
endif()

# Visual Studio's generator: -A Win32 or ARM64.
if(CMAKE_GENERATOR_PLATFORM)
  string(TOLOWER "${CMAKE_GENERATOR_PLATFORM}" platform)
  if(NOT platform STREQUAL "x64")
    set(PREFLIGHT_ERROR "This builds x64 programs only: leave out -A ${CMAKE_GENERATOR_PLATFORM}, or use -A x64.")
    return()
  endif()
endif()

# The generator's build program (MSBuild finds its own tools).
set(compiler)
if(CMAKE_GENERATOR MATCHES "^Visual Studio")
elseif(NOT CMAKE_MAKE_PROGRAM)
  if(CMAKE_GENERATOR MATCHES "Ninja")
    set(tool ninja)
  elseif(CMAKE_GENERATOR STREQUAL "NMake Makefiles")
    set(tool nmake)
  elseif(CMAKE_GENERATOR STREQUAL "MinGW Makefiles")
    set(tool mingw32-make)
  else()
    set(tool make)
  endif()
  find_program(PREFLIGHT_MAKE ${tool} NO_CACHE)
  if(NOT PREFLIGHT_MAKE)
    set(PREFLIGHT_ERROR "${tool} is not on PATH, for CMake's ${CMAKE_GENERATOR} generator: use .\\build.cmd, a Visual Studio developer prompt, or another generator (-G).")
    return()
  endif()
  set(make "${PREFLIGHT_MAKE}")
else()
  set(make "${CMAKE_MAKE_PROGRAM}")
endif()

# The C compiler CMake will choose: the one asked for, or else the first
# on PATH (with NMake, cl).
if(CMAKE_GENERATOR MATCHES "^Visual Studio")
  set(compiler cl)
elseif(CMAKE_C_COMPILER)
  set(compiler "${CMAKE_C_COMPILER}")
  find_program(PREFLIGHT_CC "${compiler}" NO_CACHE)
  if(NOT PREFLIGHT_CC)
    set(PREFLIGHT_ERROR "The C compiler ${compiler} is not on PATH: use .\\build.cmd, a Visual Studio developer prompt (for cl), or put MinGW-w64's bin folder on PATH (for gcc).")
    return()
  endif()
elseif(DEFINED ENV{CC})
  set(compiler "$ENV{CC}")	# CMake says if it is missing
else()
  if(CMAKE_GENERATOR MATCHES "NMake")
    set(names cl)
  else()
    set(names cc gcc cl bcc xlc icx clang)
  endif()
  find_program(PREFLIGHT_CC NAMES ${names} NAMES_PER_DIR NO_CACHE)
  if(NOT PREFLIGHT_CC)
    set(PREFLIGHT_ERROR "No C compiler is on PATH: use .\\build.cmd (it finds Visual Studio), a Visual Studio developer prompt, or put MinGW-w64's bin folder on PATH.")
    return()
  endif()
  set(compiler "${PREFLIGHT_CC}")
endif()

# A folder whose name has characters outside Windows' ANSI code page (for
# Western languages é is in it, θ and 中 are not): MinGW's tools, Ninja
# before 1.13, NMake and MASM cannot open files there.  Ninja 1.13 with cl
# can, when the console's code page is UTF-8: cl names the headers a file
# includes in that code page, and Ninja reads them as UTF-8.
foreach(path "${CMAKE_SOURCE_DIR}" "${CMAKE_BINARY_DIR}")
  if(path MATCHES "^[ -~]*$")
    continue()
  endif()
  execute_process(
    COMMAND ${CMAKE_COMMAND} -E env "PREFLIGHT_PATH=${path}"
      powershell -NoProfile -Command "$e = [Text.Encoding]::Default; $e.GetString($e.GetBytes($env:PREFLIGHT_PATH)) -ceq $env:PREFLIGHT_PATH"
    OUTPUT_VARIABLE ansi OUTPUT_STRIP_TRAILING_WHITESPACE ERROR_QUIET)
  if(NOT ansi STREQUAL "False")
    continue()
  endif()
  file(TO_NATIVE_PATH "${path}" path)
  set(where "${path}, whose name has characters outside Windows' code page")
  get_filename_component(name "${compiler}" NAME_WE)
  if(NOT name STREQUAL "cl")
    set(PREFLIGHT_ERROR "MinGW's tools cannot open files in ${where}: build in another folder, or with Visual Studio (.\\build.cmd).")
    return()
  endif()
  if(NOT CMAKE_GENERATOR MATCHES "Ninja")
    set(PREFLIGHT_ERROR "Only Ninja can build in ${where}: use .\\build.cmd, or -G Ninja, or another folder.")
    return()
  endif()
  execute_process(COMMAND "${make}" --version
    OUTPUT_VARIABLE version OUTPUT_STRIP_TRAILING_WHITESPACE ERROR_QUIET)
  if(version VERSION_LESS 1.13)
    set(PREFLIGHT_ERROR "Ninja ${version} cannot open files in ${where}: use Ninja 1.13 or later (.\\build.cmd uses Visual Studio's), or another folder.")
    return()
  endif()
  execute_process(COMMAND cmd /d /c chcp
    OUTPUT_VARIABLE chcp OUTPUT_STRIP_TRAILING_WHITESPACE ERROR_QUIET)
  if(chcp MATCHES "([0-9]+)" AND NOT CMAKE_MATCH_1 STREQUAL "65001")
    set(PREFLIGHT_ERROR "cl names files in the console's code page, ${CMAKE_MATCH_1}, which cannot spell ${where}: run chcp 65001 first (.\\build.cmd does), or build in another folder.")
    return()
  endif()
endforeach()

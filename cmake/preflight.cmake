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

if(CMAKE_GENERATOR MATCHES "^Visual Studio")
  return()			# MSBuild finds its own tools
endif()

# The generator's build program.
if(NOT CMAKE_MAKE_PROGRAM)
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
if(CMAKE_C_COMPILER)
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

# MinGW's tools, and Ninja before 1.13, cannot open files whose paths have
# characters outside Windows' ANSI code page (for Western languages é is
# in it, θ and 中 are not).
foreach(path "${CMAKE_SOURCE_DIR}" "${CMAKE_BINARY_DIR}")
  if(path MATCHES "^[ -~]*$")
    continue()
  endif()
  execute_process(
    COMMAND ${CMAKE_COMMAND} -E env "PREFLIGHT_PATH=${path}"
      powershell -NoProfile -Command "$e = [Text.Encoding]::Default; $e.GetString($e.GetBytes($env:PREFLIGHT_PATH)) -ceq $env:PREFLIGHT_PATH"
    OUTPUT_VARIABLE ansi OUTPUT_STRIP_TRAILING_WHITESPACE ERROR_QUIET)
  if(ansi STREQUAL "False")
    get_filename_component(name "${compiler}" NAME_WE)
    if(NOT name STREQUAL "cl")
      set(PREFLIGHT_ERROR "MinGW's tools cannot open files in ${path}: its name has characters outside Windows' code page.  Build in another folder, or with Visual Studio (.\\build.cmd).")
      return()
    endif()
    if(CMAKE_GENERATOR MATCHES "Ninja")
      execute_process(COMMAND "${make}" --version
        OUTPUT_VARIABLE version OUTPUT_STRIP_TRAILING_WHITESPACE ERROR_QUIET)
      if(version VERSION_LESS 1.13)
        set(PREFLIGHT_ERROR "Ninja ${version} cannot open files in ${path}: its name has characters outside Windows' code page.  Use Ninja 1.13 or later (.\\build.cmd uses Visual Studio's), or build in another folder.")
        return()
      endif()
    endif()
  endif()
endforeach()

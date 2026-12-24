# MIT/GNU Scheme and scmutils for 64-bit Windows.
#
#   cmake --preset msvc      (or mingw)
#   cmake --build --preset msvc
#
# makes build\msvc\bin\mit-scheme.exe and mechanics.exe.  Targets besides
# the default: smoke (a quick test, with repl), repl (the line editor,
# typed at), editors (what SLIME, xscheme.el and the editors that use
# pipes get), check (MIT's test suite, with repl and editors), bench
# (timings), package (the zip to publish).
#
# The steps, each in build\<toolchain>:
#   microcode.exe   the C program (src/microcode/);
#   bootstrap/      MIT's x86-64 release, downloaded once: its compiled
#                   Scheme code, and a Unix band that compiles this
#                   repository's runtime files for Windows;
#   lib/            the Scheme library: the release's code with this
#                   repository's runtime (cmake/make-library.cmake);
#   lib/*.com       the bands: runtime.com, then all.com (with the
#                   compiler and the REPL line editor), then
#                   mechanics.com (with scmutils);
#   bin/            mit-scheme.exe: the microcode with the bands and the
#                   debugging information built in; mechanics.exe.
# Logs are in build\<toolchain>\logs.

cmake_minimum_required(VERSION 3.21)
include(cmake/preflight.cmake)
if(PREFLIGHT_ERROR)
  message(FATAL_ERROR "${PREFLIGHT_ERROR}")
endif()
project(mit-scheme VERSION 12.1 LANGUAGES C RC)

if(NOT WIN32)
  message(FATAL_ERROR "This builds Windows programs, and this CMake makes ${CMAKE_SYSTEM_NAME} ones: use .\\build.cmd, or a Windows CMake (in MSYS2, the mingw64 shell's).")
endif()
# Another compiler that CMake found first on PATH: clang, or a Cygwin gcc.
if(NOT (MSVC AND CMAKE_C_COMPILER_ID STREQUAL "MSVC")
    AND NOT (MINGW AND CMAKE_C_COMPILER_ID STREQUAL "GNU"))
  message(FATAL_ERROR "This builds with Visual Studio's cl or MinGW-w64's gcc, not ${CMAKE_C_COMPILER}: use .\\build.cmd, or -DCMAKE_C_COMPILER=cl (or gcc) in a new build folder.")
endif()
# /std:c11 is new in Visual Studio 2019 16.8.
if(MSVC AND MSVC_VERSION LESS 1928)
  message(FATAL_ERROR "This needs Visual Studio 2019 16.8 or later, and cl is ${CMAKE_C_COMPILER_VERSION}: update Visual Studio, or use .\\build.cmd mingw.")
endif()
# A 32-bit or an ARM compiler (vcvars32, a 32-bit MinGW).
if(NOT CMAKE_SIZEOF_VOID_P EQUAL 8
    OR (MSVC AND NOT CMAKE_C_COMPILER_ARCHITECTURE_ID STREQUAL "x64"))
  if(CMAKE_C_COMPILER_ARCHITECTURE_ID)
    set(kind ${CMAKE_C_COMPILER_ARCHITECTURE_ID})
  else()
    math(EXPR kind "8 * ${CMAKE_SIZEOF_VOID_P}")
    set(kind ${kind}-bit)
  endif()
  message(FATAL_ERROR "This builds x64 programs only, and the C compiler makes ${kind} ones: use .\\build.cmd, a Visual Studio x64 prompt, or a 64-bit MinGW-w64 gcc.")
endif()

if(MSVC)
  enable_language(ASM_MASM)
else()
  enable_language(ASM)
endif()

# One program, whatever the configuration asked for: Visual Studio, and
# Ninja with cl, build Debug unless told otherwise, and gcc with no
# CMAKE_BUILD_TYPE builds unoptimised.  Every configuration has the
# Release flags.
if(NOT CMAKE_BUILD_TYPE)
  set(CMAKE_BUILD_TYPE Release)
endif()
foreach(config DEBUG RELWITHDEBINFO MINSIZEREL)
  foreach(lang C RC ASM ASM_MASM)
    set(CMAKE_${lang}_FLAGS_${config} "${CMAKE_${lang}_FLAGS_RELEASE}")
  endforeach()
  set(CMAKE_EXE_LINKER_FLAGS_${config} "${CMAKE_EXE_LINKER_FLAGS_RELEASE}")
endforeach()

# No DLLs but Windows' own: MSVC's C runtime linked in (MinGW: -static).
set(CMAKE_MSVC_RUNTIME_LIBRARY MultiThreaded)

# The programs, in bin with any generator (a generator expression stops
# Visual Studio's from adding bin\Debug or bin\Release).
set(BIN_DIR "${CMAKE_BINARY_DIR}/bin")
set(LIB_DIR "${CMAKE_BINARY_DIR}/lib")
set(LOG_DIR "${CMAKE_BINARY_DIR}/logs")
file(MAKE_DIRECTORY "${LOG_DIR}")

add_subdirectory(src/microcode)

# ---- Stage 0: MIT's release ----

set(RELEASE_FILE mit-scheme-12.1-x86-64.tar.gz)
set(RELEASE_URL https://ftp.gnu.org/gnu/mit-scheme/stable.pkg/12.1/${RELEASE_FILE})
set(RELEASE_SHA256 8cfbb21b0e753ab8874084522e4acfec7cadf83e516098e4ab788368b748ae0c)
# Shared by the toolchains' build folders.  To build offline, put the
# file there first.
set(DOWNLOADS "${PROJECT_SOURCE_DIR}/build/downloads")
set(BOOTSTRAP "${CMAKE_BINARY_DIR}/bootstrap")
set(RELEASE "${BOOTSTRAP}/mit-scheme-12.1/src")

if(NOT EXISTS "${DOWNLOADS}/${RELEASE_FILE}")
  message(NOTICE "Downloading ${RELEASE_URL}")
  # (A proxy is taken from HTTPS_PROXY.)
  file(DOWNLOAD "${RELEASE_URL}" "${DOWNLOADS}/${RELEASE_FILE}.part"
    INACTIVITY_TIMEOUT 60 STATUS status)
  list(GET status 0 code)
  list(GET status 1 why)
  string(REPLACE "\"" "" why "${why}")
  if(code EQUAL 0)
    file(SHA256 "${DOWNLOADS}/${RELEASE_FILE}.part" hash)
    if(NOT hash STREQUAL RELEASE_SHA256)
      set(code 1)
      set(why "what came is not MIT's file")
    endif()
  endif()
  if(NOT code EQUAL 0)
    file(REMOVE "${DOWNLOADS}/${RELEASE_FILE}.part")
    file(TO_NATIVE_PATH "${DOWNLOADS}" folder)
    message(FATAL_ERROR "Could not download ${RELEASE_URL} (${why}).  "
      "Download it in a browser into ${folder}, or, behind a proxy, set "
      "HTTPS_PROXY.")
  endif()
  file(RENAME "${DOWNLOADS}/${RELEASE_FILE}.part" "${DOWNLOADS}/${RELEASE_FILE}")
endif()
if(NOT EXISTS "${BOOTSTRAP}/unpacked")
  file(SHA256 "${DOWNLOADS}/${RELEASE_FILE}" hash)
  if(NOT hash STREQUAL RELEASE_SHA256)
    file(TO_NATIVE_PATH "${DOWNLOADS}/${RELEASE_FILE}" file)
    message(FATAL_ERROR "${file} is not MIT's file, or not all of it: delete it, and the build downloads it again.")
  endif()
  message(NOTICE "Unpacking ${RELEASE_FILE}")
  file(REMOVE_RECURSE "${BOOTSTRAP}")
  set(parts lib/all.com etc/optiondb.scm runtime sf cref star-parser compiler
    sos libraries)
  list(TRANSFORM parts PREPEND "mit-scheme-12.1/src/")
  # The tarball has symbolic links.  Without Developer Mode, Windows does
  # not let CMake make them, so it skips them (quietly here); with it, it
  # makes them, but compiler/machine as a link to a file, not a folder.
  # So remove any that were made: the compiler's are made as copies below.
  file(MAKE_DIRECTORY "${BOOTSTRAP}")
  execute_process(
    COMMAND ${CMAKE_COMMAND} -E tar xzf "${DOWNLOADS}/${RELEASE_FILE}" ${parts}
    WORKING_DIRECTORY "${BOOTSTRAP}" OUTPUT_QUIET ERROR_QUIET)
  file(GLOB_RECURSE unpacked LIST_DIRECTORIES true "${BOOTSTRAP}/*")
  foreach(path IN LISTS unpacked)
    if(IS_SYMLINK "${path}")
      file(REMOVE "${path}")
    endif()
  endforeach()
  if(NOT EXISTS "${RELEASE}/lib/all.com" OR NOT EXISTS "${RELEASE}/runtime/make.com")
    message(FATAL_ERROR "Could not unpack ${DOWNLOADS}/${RELEASE_FILE}")
  endif()
  file(COPY "${RELEASE}/compiler/machines/x86-64/"
    DESTINATION "${RELEASE}/compiler/machine")
  foreach(f compiler.sf compiler.cbf compiler.pkg make.bin make.com)
    file(COPY "${RELEASE}/compiler/machine/${f}" DESTINATION "${RELEASE}/compiler")
  endforeach()
  file(TOUCH "${BOOTSTRAP}/unpacked")
endif()

# ---- The library and the bands ----

# A step in Scheme: ${RUN_SCHEME} -D ... -P ${SCHEME_STEP}.  Its temporary
# files (the compiler's _scm_tmp.N) go in this tree, not in %TEMP%, where
# a build with the other toolchain, or in another clone, would race for
# the same names.
set(SCHEME_TEMP ${CMAKE_BINARY_DIR}/tmp)
set(RUN_SCHEME ${CMAKE_COMMAND} -D PROGRAM=$<TARGET_FILE:microcode> -D LIBRARY=${LIB_DIR}
  -D TEMP_DIR=${SCHEME_TEMP})
set(SCHEME_STEP ${PROJECT_SOURCE_DIR}/cmake/run-scheme.cmake)

file(GLOB RUNTIME_SOURCES CONFIGURE_DEPENDS src/runtime/*.scm src/runtime/*.pkg)
add_custom_command(
  OUTPUT "${LIB_DIR}/library.stamp"
  COMMAND ${CMAKE_COMMAND} -D PROGRAM=$<TARGET_FILE:microcode>
    -D RELEASE=${RELEASE} -D SOURCE=${PROJECT_SOURCE_DIR} -D LIBRARY=${LIB_DIR}
    -D TEMP_DIR=${SCHEME_TEMP} -D LOG_DIR=${LOG_DIR}
    -P ${PROJECT_SOURCE_DIR}/cmake/make-library.cmake
  COMMAND ${CMAKE_COMMAND} -E touch "${LIB_DIR}/library.stamp"
  # Every step after this one starts from nothing (lib\scmutils and repl
  # are deleted first), so a rebuild makes what a clean build makes.
  # The library and bands depend on the microcode that makes them: on
  # the format of what it saves, and on how its primitives behave.
  DEPENDS microcode ${RUNTIME_SOURCES} cmake/make-library.cmake
    src/bands/make-library.scm cmake/run-scheme.cmake
  COMMENT "Making the Scheme library (MIT's release compiles the runtime files)"
  VERBATIM)

add_custom_command(
  OUTPUT "${LIB_DIR}/runtime.com"
  COMMAND ${RUN_SCHEME} -D FASL=make.com -D DIRECTORY=${LIB_DIR}/runtime
    -D INPUT=${PROJECT_SOURCE_DIR}/src/bands/runtime-band.scm
    -D LOG=${LOG_DIR}/runtime-band.log -P ${SCHEME_STEP}
  DEPENDS "${LIB_DIR}/library.stamp" src/bands/runtime-band.scm
  COMMENT "Making runtime.com (the cold load of the runtime)"
  VERBATIM)

file(GLOB REPL_SOURCES CONFIGURE_DEPENDS src/repl/*.scm)
add_custom_command(
  OUTPUT "${LIB_DIR}/all.com" "${LIB_DIR}/runtime-sources.fasl"
  COMMAND ${CMAKE_COMMAND} -E rm -rf "${CMAKE_BINARY_DIR}/repl"
  COMMAND ${CMAKE_COMMAND} -E copy_directory "${PROJECT_SOURCE_DIR}/src/repl"
    "${CMAKE_BINARY_DIR}/repl"
  COMMAND ${RUN_SCHEME} -D BAND=runtime.com -D DIRECTORY=${LIB_DIR}
    -D INPUT=${PROJECT_SOURCE_DIR}/src/bands/all-band.scm -D LOG=${LOG_DIR}/all-band.log -P ${SCHEME_STEP}
  DEPENDS "${LIB_DIR}/runtime.com" ${REPL_SOURCES} src/bands/all-band.scm
  COMMENT "Making all.com (with the compiler and the line editor)"
  VERBATIM)

file(GLOB_RECURSE SCMUTILS_SOURCES CONFIGURE_DEPENDS src/scmutils/*)
add_custom_command(
  OUTPUT "${LIB_DIR}/scmutils.stamp"
  COMMAND ${CMAKE_COMMAND} -E rm -rf "${LIB_DIR}/scmutils"
  COMMAND ${CMAKE_COMMAND} -E copy_directory "${PROJECT_SOURCE_DIR}/src/scmutils"
    "${LIB_DIR}/scmutils"
  COMMAND ${RUN_SCHEME} -D BAND=all.com -D BATCH=1 -D DIRECTORY=${LIB_DIR}/scmutils
    -D INPUT=${PROJECT_SOURCE_DIR}/src/bands/scmutils-compile.scm
    -D LOG=${LOG_DIR}/scmutils-compile.log -P ${SCHEME_STEP}
  COMMAND ${CMAKE_COMMAND} -E touch "${LIB_DIR}/scmutils.stamp"
  DEPENDS "${LIB_DIR}/all.com" ${SCMUTILS_SOURCES} src/bands/scmutils-compile.scm
  COMMENT "Compiling scmutils"
  VERBATIM)

add_custom_command(
  OUTPUT "${LIB_DIR}/mechanics.com" "${LIB_DIR}/scmutils-sources.fasl"
  COMMAND ${RUN_SCHEME} -D BAND=all.com -D BATCH=1 -D DIRECTORY=${LIB_DIR}/scmutils
    -D INPUT=${PROJECT_SOURCE_DIR}/src/bands/mechanics-band.scm
    -D LOG=${LOG_DIR}/mechanics-band.log -P ${SCHEME_STEP}
  DEPENDS "${LIB_DIR}/scmutils.stamp" src/bands/mechanics-band.scm
  COMMENT "Making mechanics.com (with scmutils)"
  VERBATIM)

# ---- mit-scheme.exe: the microcode with the library built in ----

add_custom_command(
  OUTPUT "${CMAKE_BINARY_DIR}/library.rc"
  COMMAND ${CMAKE_COMMAND} -D LIBRARY=${LIB_DIR} -D OUTPUT=${CMAKE_BINARY_DIR}/library.rc
    -P ${PROJECT_SOURCE_DIR}/cmake/library-rc.cmake
  DEPENDS "${LIB_DIR}/all.com" "${LIB_DIR}/mechanics.com"
    "${LIB_DIR}/scmutils-sources.fasl" "${LIB_DIR}/runtime-sources.fasl"
    cmake/library-rc.cmake
  COMMENT "Listing the files to build into mit-scheme.exe"
  VERBATIM)
add_microcode_program(mit-scheme)
target_sources(mit-scheme PRIVATE "${CMAKE_BINARY_DIR}/library.rc")
set_target_properties(mit-scheme PROPERTIES RUNTIME_OUTPUT_DIRECTORY "$<1:${BIN_DIR}>")

# ---- Tests ----

# Drives the programs in a pseudoconsole, optionally on a desktop of its
# own, so that graphics windows open where no one sees them.
add_executable(ptytest tools/ptytest.c)
target_link_libraries(ptytest PRIVATE gdi32 user32)
set_target_properties(ptytest PROPERTIES EXCLUDE_FROM_ALL TRUE)

# The REPL's line editor, typed at in a pseudoconsole (tests/repl/).
set(REPL_TEST ${CMAKE_COMMAND} -D BIN=${BIN_DIR} -D PTYTEST=$<TARGET_FILE:ptytest>
  -D SOURCE=${PROJECT_SOURCE_DIR}/tests/repl -D WORK=${CMAKE_BINARY_DIR}/repl
  -P ${PROJECT_SOURCE_DIR}/cmake/repl.cmake)
add_custom_target(repl
  COMMAND ${REPL_TEST}
  DEPENDS mit-scheme mechanics ptytest
  COMMENT "Typing at the REPL"
  USES_TERMINAL
  VERBATIM)

# What editors get: SWANK for SLIME, --emacs for xscheme.el, and pipes
# for cmuscheme, Geiser and Conjure (tests/editors/, with Python 3).
find_package(Python3 COMPONENTS Interpreter)
set(EDITORS_TEST ${CMAKE_COMMAND} -D BIN=${BIN_DIR} -D PTYTEST=$<TARGET_FILE:ptytest>
  "-D PYTHON=${Python3_EXECUTABLE}" -D SOURCE=${PROJECT_SOURCE_DIR}/tests/editors
  -D WORK=${CMAKE_BINARY_DIR}/editors -P ${PROJECT_SOURCE_DIR}/cmake/editors.cmake)
add_custom_target(editors
  COMMAND ${EDITORS_TEST}
  DEPENDS mit-scheme mechanics ptytest
  COMMENT "Checking what editors get: SWANK for SLIME, --emacs, pipes"
  USES_TERMINAL
  VERBATIM)

# test-process and test-syncproc run /bin/sh and cat, and wait for Unix
# signals.  MinGW's libm raises no floating-point exception flags for
# its special cases (log 0, exp of a huge number, ...).
set(EXPECTED_FAILURES runtime/test-process runtime/test-syncproc)
if(NOT MSVC)
  list(APPEND EXPECTED_FAILURES microcode/test-flonum-except runtime/test-floenv)
endif()

add_custom_target(check
  COMMAND ${CMAKE_COMMAND} -D PROGRAM=$<TARGET_FILE:mit-scheme> -D LIBRARY=${LIB_DIR}
    -D SOURCE=${PROJECT_SOURCE_DIR}/tests -D WORK=${CMAKE_BINARY_DIR}/tests
    -D LOG=${LOG_DIR}/check.log "-D EXPECTED_FAILURES=${EXPECTED_FAILURES}"
    -P ${PROJECT_SOURCE_DIR}/cmake/run-tests.cmake
  COMMAND ${REPL_TEST}
  COMMAND ${EDITORS_TEST}
  DEPENDS mit-scheme mechanics ptytest
  COMMENT "Running MIT's tests (about a minute), then the REPL's and the editors'"
  USES_TERMINAL
  VERBATIM)

add_custom_target(smoke
  COMMAND ${CMAKE_COMMAND} -D BIN=${BIN_DIR} -D SOURCE=${PROJECT_SOURCE_DIR}/tests/smoke
    -D WORK=${CMAKE_BINARY_DIR}/smoke -P ${PROJECT_SOURCE_DIR}/cmake/smoke.cmake
  COMMAND ${REPL_TEST}
  DEPENDS mit-scheme mechanics ptytest
  COMMENT "Running tests/smoke/smoke.scm with both programs, then typing at the REPL"
  USES_TERMINAL
  VERBATIM)

# Timings: start-up, scmutils, and a plot of many points, which is drawn
# on a desktop of its own.  Writes build\<toolchain>\bench\bench.txt.
add_custom_target(bench
  COMMAND ${CMAKE_COMMAND} -D BIN=${BIN_DIR} -D PTYTEST=$<TARGET_FILE:ptytest>
    -D SOURCE=${PROJECT_SOURCE_DIR}/tests/bench -D WORK=${CMAKE_BINARY_DIR}/bench
    -P ${PROJECT_SOURCE_DIR}/cmake/bench.cmake
  DEPENDS mit-scheme mechanics ptytest
  COMMENT "Timing the programs (about a minute)"
  USES_TERMINAL
  VERBATIM)

# ---- The zip to publish ----

add_custom_target(package
  COMMAND ${CMAKE_COMMAND} -D BIN=${BIN_DIR} -D SOURCE=${PROJECT_SOURCE_DIR}
    -D OUTPUT=${CMAKE_BINARY_DIR} -P ${PROJECT_SOURCE_DIR}/cmake/package.cmake
  DEPENDS mit-scheme mechanics
  COMMENT "Making the zip"
  VERBATIM)

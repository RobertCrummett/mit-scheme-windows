# The microcode: MIT Scheme's C program.  config.h replaces upstream's
# configure.  Its objects make three programs:
#   microcode.exe       the bare program, which the build runs;
#   bin/mechanics.exe   the same, named so that it starts scmutils (with
#                       the bands in mit-scheme.exe beside it);
#   bin/mit-scheme.exe  the same with the bands built in (../../CMakeLists.txt).

set(GENERATED "${CMAKE_CURRENT_BINARY_DIR}/generated")

set(CORE
  artutl avltree bkpt bignum bigprm bitstr boot bytevector chacha12
  chacha20 chacha8 char daemon debug dfloat error extern fasdump fasl
  fasload fixnum floenv flonum fma gcloop generic hooks hunk intern
  interp intprm keccak list lookprm lookup md5 memmag missing obstack
  option osscheme ostty outf prchacha prentropy prim primutl prkeccak
  prmd5 ptrvec purify purutl regex rgxprim step storage string syntax
  sysprim term transact utabmd utils vector wind)
set(COMPILED_CODE cmpint comutl cmpintmd/x86-64)
# OS-independent primitives (pruxsock is generic despite its name).
set(OS_PRIMITIVES
  prosenv prosfile prosfs prosio prosproc prosterm prostty pruxsock)
set(WINDOWS
  intext ntconsole ntembed ntentropy ntenv ntfile ntfs ntgraph ntio
  ntproc ntraster ntsig ntsock nttop nttrap nttty prntenv prntfs prntio)

set(SOURCES)
foreach(f IN LISTS CORE COMPILED_CODE OS_PRIMITIVES WINDOWS)
  list(APPEND SOURCES "${CMAKE_CURRENT_SOURCE_DIR}/${f}.c")
endforeach()

file(CONFIGURE OUTPUT "${GENERATED}/cmpintmd.h"
  CONTENT "#include \"cmpintmd/x86-64.h\"\n")
file(CONFIGURE OUTPUT "${GENERATED}/cmpintmd-config.h"
  CONTENT "#include \"cmpintmd/x86-64-config.h\"\n")

# For C only: windres cuts include folders at spaces.
set(C_INCLUDES
  "$<$<COMPILE_LANGUAGE:C>:${CMAKE_CURRENT_SOURCE_DIR};${GENERATED}>")

# The table of primitives, sorted by name (the microcode looks them up
# by binary search).  findprim reads the list of sources from a file: on
# its command line they can pass cmd's 8191-character limit.
add_executable(findprim findprim.c findprim.rc)
target_include_directories(findprim PRIVATE ${C_INCLUDES})
target_compile_definitions(findprim PRIVATE HAVE_CONFIG_H MIT_SCHEME)
set_property(SOURCE findprim.rc APPEND PROPERTY
  OBJECT_DEPENDS "${CMAKE_CURRENT_SOURCE_DIR}/mit-scheme.manifest")
if(MSVC)
  target_link_options(findprim PRIVATE /MANIFEST:NO)
endif()
string(REPLACE ";" "\n" FINDPRIM_SOURCES "${SOURCES}")
file(CONFIGURE OUTPUT "${GENERATED}/findprim-sources.txt"
  CONTENT "${FINDPRIM_SOURCES}\n")
add_custom_command(
  OUTPUT "${GENERATED}/usrdef.c"
  COMMAND findprim -o "${GENERATED}/usrdef.c" -l "${GENERATED}/findprim-sources.txt"
  DEPENDS findprim ${SOURCES} "${GENERATED}/findprim-sources.txt"
  COMMENT "Making the table of primitives"
  VERBATIM)

# The interface between C and compiled Scheme code, cmpauxmd.s (GNU as)
# and cmpauxmd.asm (MASM), made from cmpauxmd/x86-64.m4 by
# tools/gen-cmpauxmd.sh and tools/gas-to-masm.py.  (Beside the C files,
# as upstream's build puts cmpauxmd.s: in cmpauxmd/, the MASM object
# would be named for its folder, which Visual Studio's MASM rule does
# not make.)
if(MSVC)
  set(CMPAUXMD cmpauxmd.asm)
else()
  set(CMPAUXMD cmpauxmd.s)
endif()
# Both are committed, so that a build needs neither m4 nor Python.  Each
# names the x86-64.m4 it comes from by its SHA-256: after a change to
# x86-64.m4 the build stops until they are made again.
file(SHA256 "${CMAKE_CURRENT_SOURCE_DIR}/cmpauxmd/x86-64.m4" M4_SHA256)
foreach(made cmpauxmd.s cmpauxmd.asm)
  file(READ "${CMAKE_CURRENT_SOURCE_DIR}/${made}" head LIMIT 512)
  string(FIND "${head}" "SHA-256 ${M4_SHA256}" at)
  if(at EQUAL -1)
    message(FATAL_ERROR "src/microcode/${made} is not made from "
      "cmpauxmd/x86-64.m4: run tools/gen-cmpauxmd.sh, then "
      "tools/gas-to-masm.py, and check with tools/check-masm.ps1.")
  endif()
endforeach()
set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS
  cmpauxmd/x86-64.m4 cmpauxmd.s cmpauxmd.asm)

add_library(microcode-objects OBJECT
  ${SOURCES} "${GENERATED}/usrdef.c" ${CMPAUXMD})
target_include_directories(microcode-objects PRIVATE ${C_INCLUDES})
target_compile_definitions(microcode-objects PRIVATE HAVE_CONFIG_H MIT_SCHEME)
if(MSVC)
  # Warnings about upstream's style, which is correct as written, are off
  # (GCC's -Wall has none of them):
  target_compile_options(microcode-objects PRIVATE
    $<$<COMPILE_LANGUAGE:C>:/std:c11 /W3 /fp:strict
      # 64-bit values (intptr_t, size_t) stored in int or long that hold
      # them: argument numbers, characters, lengths checked before.
      /wd4244 /wd4267
      # Comparisons of signed with unsigned values, all non-negative.
      /wd4018
      # Unsigned negation, modular on purpose (stack offsets).
      /wd4146
      # POSIX names (open, read), C functions Microsoft calls unsafe
      # (strcpy, sprintf), and GetVersionEx: used as they are meant to be.
      /wd4996>
    # The assembler: no banner, and no "Assembling: cmpauxmd.asm".
    $<$<COMPILE_LANGUAGE:ASM_MASM>:/nologo /quiet>)
else()
  # IEEE floating point, as upstream's configure asks; a 64-bit off_t
  # (config.h) in every file, whatever it includes first.  The errors
  # are GCC 14's defaults, for older versions.
  target_compile_definitions(microcode-objects PRIVATE _FILE_OFFSET_BITS=64)
  target_compile_options(microcode-objects PRIVATE
    $<$<COMPILE_LANGUAGE:C>:-frounding-math -fno-builtin-floor -Wall
      -Werror=incompatible-pointer-types -Werror=int-conversion
      -Werror=implicit-function-declaration>)
endif()

# A program of the microcode's objects, with the manifest and the
# version information (mit-scheme.rc).
function(add_microcode_program target)
  set(rc "${CMAKE_CURRENT_FUNCTION_LIST_DIR}/mit-scheme.rc")
  add_executable(${target} $<TARGET_OBJECTS:microcode-objects> ${rc})
  set_property(SOURCE ${rc} TARGET_DIRECTORY ${target} APPEND PROPERTY
    OBJECT_DEPENDS "${CMAKE_CURRENT_FUNCTION_LIST_DIR}/mit-scheme.manifest")
  target_link_libraries(${target} PRIVATE
    ws2_32 user32 gdi32 bcrypt ole32 comdlg32 windowscodecs)
  if(MSVC)
    # The manifest is in the resources.  Not CET-compatible: compiled
    # Scheme code returns to addresses it pushed itself, which a shadow
    # stack would stop.
    target_link_options(${target} PRIVATE /MANIFEST:NO /CETCOMPAT:NO)
    # Only graphics uses these two (WIC and the Save As dialog), so they
    # load when it first does, not before every start.  GNU ld has no
    # delayed imports.
    target_link_options(${target} PRIVATE
      /DELAYLOAD:ole32.dll /DELAYLOAD:comdlg32.dll)
    target_link_libraries(${target} PRIVATE delayimp)
  else()
    target_link_options(${target} PRIVATE -static)
  endif()
endfunction()

add_microcode_program(microcode)
add_microcode_program(mechanics)
set_target_properties(mechanics PROPERTIES RUNTIME_OUTPUT_DIRECTORY "$<1:${BIN_DIR}>")

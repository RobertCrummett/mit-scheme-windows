# Build the MIT/GNU Scheme microcode (mit-scheme.exe) natively for 64-bit
# Windows, with MinGW-w64 GCC or Microsoft Visual C.  No Cygwin, no MSYS,
# no autoconf: config.h in this directory replaces configure.
#
#   cmake -S windows/microcode -B build/mingw -G Ninja -DCMAKE_C_COMPILER=gcc \
#         -DCMAKE_BUILD_TYPE=RelWithDebInfo
#   cmake --build build/mingw
#
# (windows\tools\build-microcode.ps1 runs these.)

cmake_minimum_required(VERSION 3.20)
project(mit-scheme-microcode C)

set(MC "${CMAKE_CURRENT_SOURCE_DIR}/../../src/microcode")
set(GEN "${CMAKE_CURRENT_BINARY_DIR}/generated")
file(MAKE_DIRECTORY "${GEN}")

if(NOT CMAKE_SIZEOF_VOID_P EQUAL 8)
  message(FATAL_ERROR "64-bit Windows (x86-64) only")
endif()

# ---- Sources (from src/microcode/makegen/files-*.scm) ----

set(CORE
  artutl avltree bkpt bignum bigprm bitstr boot bytevector chacha12
  chacha20 chacha8 char daemon debug dfloat error extern fasdump fasl
  fasload fixnum floenv flonum fma gcloop generic hooks hunk intern
  interp intprm keccak list lookprm lookup md5 memmag missing obstack
  option osscheme ostty outf prchacha prentropy prim primutl prkeccak
  prmd5 ptrvec purify purutl regex rgxprim step storage string syntax
  sysprim term transact utabmd utils vector wind)
# Native-code (LIAR/x86-64) support.
set(COMPILER cmpint comutl)
# OS-independent primitives; pruxsock is generic despite its name.
# (No prospty: Windows has no pseudo-terminals.)
set(OS_PRIM
  prosenv prosfile prosfs prosio prosproc prosterm prostty
  pruxsock)
# Not built: nttterm (the TERMCAP- primitives, used only by Edwin's
# terminal screen) and the GNU termcap it needs, which wants a Unix
# termcap database.
# The Windows operating-system layer (takes the place of files-unix).
set(NT
  intext ntconsole ntentropy ntenv ntfile ntfs ntgraph ntio ntproc ntsig
  ntsock nttop nttrap nttty prntenv prntfs prntio)

set(SOURCES)
foreach(f IN LISTS CORE COMPILER OS_PRIM NT)
  list(APPEND SOURCES "${MC}/${f}.c")
endforeach()
list(APPEND SOURCES "${MC}/cmpintmd/x86-64.c")

# ---- Generated files ----

# configure links these to the machine-specific versions.
file(WRITE "${GEN}/cmpintmd.h.tmp" "#include \"cmpintmd/x86-64.h\"\n")
file(WRITE "${GEN}/cmpintmd-config.h.tmp" "#include \"cmpintmd/x86-64-config.h\"\n")
foreach(h cmpintmd.h cmpintmd-config.h)
  configure_file("${GEN}/${h}.tmp" "${GEN}/${h}" COPYONLY)
endforeach()

# findprim scans the sources for DEFINE_PRIMITIVE and writes the table,
# sorted by name (the microcode looks primitives up by binary search).
# It reads the list of sources from a file, one per line: on its command
# line they could pass cmd's 8191-character limit in a deep folder, and
# a cut command line left the table unsorted, with no error.  The
# manifest (findprim.rc) lets it open names outside the code page.
enable_language(RC)
add_executable(findprim "${MC}/findprim.c"
  "${CMAKE_CURRENT_SOURCE_DIR}/findprim.rc")
# The include folders are for C only: windres (MinGW) cuts -I folders
# at spaces, and the resource scripts need none.
set(INCLUDES "${CMAKE_CURRENT_SOURCE_DIR}" "${GEN}" "${MC}")
target_include_directories(findprim PRIVATE
  "$<$<COMPILE_LANGUAGE:C>:${INCLUDES}>")
target_compile_definitions(findprim PRIVATE HAVE_CONFIG_H MIT_SCHEME)
if(MSVC)
  target_link_options(findprim PRIVATE /MANIFEST:NO)
endif()

string(REPLACE ";" "\n" FINDPRIM_SOURCES "${SOURCES}")
file(WRITE "${GEN}/findprim-sources.txt.tmp" "${FINDPRIM_SOURCES}\n")
configure_file("${GEN}/findprim-sources.txt.tmp"
  "${GEN}/findprim-sources.txt" COPYONLY)

add_custom_command(
  OUTPUT "${GEN}/usrdef.c"
  COMMAND findprim -o "${GEN}/usrdef.c" -l "${GEN}/findprim-sources.txt"
  DEPENDS findprim ${SOURCES} "${GEN}/findprim-sources.txt"
  COMMENT "Generating usrdef.c (primitive table)"
  VERBATIM)

# The assembly interface between C and compiled Scheme code.
if(MSVC)
  enable_language(ASM_MASM)
  set(CMPAUXMD "${CMAKE_CURRENT_SOURCE_DIR}/cmpauxmd-x86-64.asm")
else()
  enable_language(ASM)
  set(CMPAUXMD "${CMAKE_CURRENT_SOURCE_DIR}/cmpauxmd-x86-64.s")
endif()

# ---- The microcode ----

# The manifest (true Windows version, UTF-8 "ANSI" code page) and version
# information.
set(RESOURCES "${CMAKE_CURRENT_SOURCE_DIR}/mit-scheme.rc")
set_property(SOURCE "${RESOURCES}" "${CMAKE_CURRENT_SOURCE_DIR}/findprim.rc"
  APPEND PROPERTY OBJECT_DEPENDS
  "${CMAKE_CURRENT_SOURCE_DIR}/mit-scheme.manifest")

# MSVC: the C runtime linked in (/MT), so that the program needs no
# Visual C++ redistributable, only DLLs that come with Windows, as with
# MinGW's -static.
set(CMAKE_MSVC_RUNTIME_LIBRARY "MultiThreaded")

add_executable(mit-scheme ${SOURCES} "${GEN}/usrdef.c" "${CMPAUXMD}"
  "${RESOURCES}")
if(MSVC)
  # The manifest comes from mit-scheme.rc, not from the linker.
  # Not marked compatible with CET shadow stacks: compiled Scheme code
  # returns to addresses it pushed itself, not ones a call pushed, which
  # a shadow stack would stop (where the processor and Windows enforce
  # them for programs so marked).  GNU ld does not mark programs.
  target_link_options(mit-scheme PRIVATE /MANIFEST:NO /CETCOMPAT:NO)
endif()
target_include_directories(mit-scheme PRIVATE
  "$<$<COMPILE_LANGUAGE:C>:${INCLUDES}>")
target_compile_definitions(mit-scheme PRIVATE HAVE_CONFIG_H MIT_SCHEME)
if(NOT MSVC)
  # A 64-bit off_t (see config.h), in every file whatever it includes first.
  target_compile_definitions(mit-scheme PRIVATE _FILE_OFFSET_BITS=64)
endif()
target_link_libraries(mit-scheme PRIVATE
  ws2_32 user32 gdi32 bcrypt ole32 comdlg32 windowscodecs)

if(MSVC)
  target_compile_options(mit-scheme PRIVATE
    $<$<COMPILE_LANGUAGE:C>:/std:c11 /W3 /fp:strict>)
else()
  # As upstream's configure: IEEE semantics for floating point.
  target_compile_options(mit-scheme PRIVATE
    $<$<COMPILE_LANGUAGE:C>:-frounding-math -fno-builtin-floor -Wall
      -Wno-unused -Werror=incompatible-pointer-types
      -Werror=int-conversion -Werror=implicit-function-declaration>)
  target_link_options(mit-scheme PRIVATE -static)
endif()

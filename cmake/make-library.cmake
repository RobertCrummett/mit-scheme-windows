# Make the Scheme library, build/<toolchain>/lib:
#   cmake -D PROGRAM=microcode.exe -D RELEASE=.../mit-scheme-12.1/src
#         -D SOURCE=<repository> -D LIBRARY=<lib> -D TEMP_DIR=<dir>
#         -D LOG_DIR=<logs> -P make-library.cmake
#
# MIT's release has the whole system compiled to x86-64 code, which does
# not depend on the operating system.  The library is that code, with
# the runtime files of this repository that are new or differ from the
# release compiled again, and package descriptions for Windows
# (*-w32.pkd).  MIT's Unix band compiles them, run by this microcode:
# it is the only Scheme there is until the library exists.

cmake_minimum_required(VERSION 3.21)

# The subsystems the programs load; and *parser, only for its macros,
# which the runtime's sources use (src/bands/make-library.scm).
set(subsystems cref sf compiler sos)

file(REMOVE_RECURSE "${LIBRARY}")
foreach(dir runtime star-parser ${subsystems} libraries)
  file(COPY "${RELEASE}/${dir}" DESTINATION "${LIBRARY}")
endforeach()
file(COPY "${RELEASE}/etc/optiondb.scm" DESTINATION "${LIBRARY}")

# The runtime files to compile: those the package description names that
# the release lacks or has otherwise (line endings aside).
file(READ "${SOURCE}/src/runtime/runtime.pkg" pkg)
file(GLOB sources "${SOURCE}/src/runtime/*.scm")
set(changed)
foreach(path IN LISTS sources)
  get_filename_component(name "${path}" NAME_WE)
  string(FIND "${pkg}" "\"${name}\"" named)
  if(named EQUAL -1)
    continue()
  endif()
  set(released "${RELEASE}/runtime/${name}.scm")
  if(EXISTS "${released}")
    file(READ "${path}" a)
    file(READ "${released}" b)
    string(REPLACE "\r\n" "\n" a "${a}")
    string(REPLACE "\r\n" "\n" b "${b}")
    if(a STREQUAL b)
      continue()
    endif()
  endif()
  list(APPEND changed "${name}")
  foreach(type bin ext com bci)
    file(REMOVE "${LIBRARY}/runtime/${name}.${type}")
  endforeach()
  file(COPY "${path}" DESTINATION "${LIBRARY}/runtime")
endforeach()
file(COPY "${SOURCE}/src/runtime/runtime.pkg" DESTINATION "${LIBRARY}/runtime")
list(JOIN changed " " changed_list)	# for the log
list(TRANSFORM changed PREPEND "\"")
list(TRANSFORM changed APPEND "\"")
list(JOIN changed " " RUNTIME_FILES)
set(quoted ${subsystems})
list(TRANSFORM quoted PREPEND "\"")
list(TRANSFORM quoted APPEND "\"")
list(JOIN quoted " " SUBSYSTEMS)
configure_file("${SOURCE}/src/bands/make-library.scm"
  "${LIBRARY}/make-library.scm" @ONLY)

set(PROGRAM "${PROGRAM}")
set(BAND "${RELEASE}/lib/all.com")
set(BATCH 1)
set(UNIX_BAND 1)
set(DIRECTORY "${LIBRARY}")
set(INPUT "${LIBRARY}/make-library.scm")
set(LOG "${LOG_DIR}/make-library.log")
include("${CMAKE_CURRENT_LIST_DIR}/run-scheme.cmake")
file(APPEND "${LOG}" "\nRuntime files compiled: ${changed_list}\n")

foreach(dir runtime ${subsystems})
  file(GLOB pkd "${LIBRARY}/${dir}/*-w32.pkd")
  if(NOT pkd)
    message(FATAL_ERROR "No package description was made in ${LIBRARY}/${dir}")
  endif()
endforeach()

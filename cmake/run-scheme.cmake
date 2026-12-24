# Run one step of the build in Scheme:
#   cmake -D PROGRAM=microcode.exe -D LIBRARY=dir (-D BAND=file | -D FASL=file)
#         [-D BATCH=1] [-D UNIX_BAND=1] -D DIRECTORY=dir -D INPUT=step.scm
#         -D TEMP_DIR=dir -D LOG=file -P run-scheme.cmake
# INPUT's forms are typed at the REPL, as on a terminal.  At the end of
# its input Scheme exits with code 14 if an error left it in an error
# REPL, else 0.  Its temporary files go in TEMP_DIR, made if need be.
#
# UNIX_BAND: the program runs MIT's release band for Unix (stage 0 of the
# bootstrap).  MITSCHEME_UNIX_BAND makes the microcode say "unix", and
# that band must be given paths as /Users/..., which Windows takes as on
# the current drive and the Unix runtime as absolute.

cmake_minimum_required(VERSION 3.21)

function(unix_path path out)
  string(REGEX REPLACE "^[A-Za-z]:" "" path "${path}")
  set(${out} "${path}" PARENT_SCOPE)
endfunction()

if(NOT TEMP_DIR)
  message(FATAL_ERROR "run-scheme.cmake needs TEMP_DIR")
endif()
file(MAKE_DIRECTORY "${TEMP_DIR}")
# The runtime takes the first of these that names a folder.
foreach(name TMPDIR TEMP TMP)
  set(ENV{${name}} "${TEMP_DIR}")
endforeach()

set(library "${LIBRARY}")
set(band "${BAND}")
set(fasl "${FASL}")
if(UNIX_BAND)
  unix_path("${LIBRARY}" library)
  unix_path("${BAND}" band)
  unix_path("${TEMP_DIR}" temp_dir)
  set(ENV{MITSCHEME_UNIX_BAND} 1)
  set(ENV{HOME} "${library}")
  set(ENV{TMPDIR} "${temp_dir}")
endif()

set(command "${PROGRAM}" --library "${library}")
if(BAND)
  list(APPEND command --band "${band}")
else()
  list(APPEND command --fasl "${fasl}")
endif()
if(BATCH)
  list(APPEND command --batch-mode)
endif()
if(BAND)
  list(APPEND command --no-init-file)
endif()
if(UNIX_BAND)
  # The step's working directory, which that band cannot parse as
  # Windows gives it.
  unix_path("${DIRECTORY}" directory)
  list(APPEND command --args "${directory}/")
endif()

execute_process(
  COMMAND ${command}
  WORKING_DIRECTORY "${DIRECTORY}"
  INPUT_FILE "${INPUT}"
  OUTPUT_FILE "${LOG}"
  ERROR_FILE "${LOG}"
  RESULT_VARIABLE result)
if(NOT result STREQUAL "0")
  file(STRINGS "${LOG}" lines)
  list(LENGTH lines n)
  math(EXPR first "${n} - 30")
  if(first LESS 0)
    set(first 0)
  endif()
  list(SUBLIST lines ${first} 30 tail)
  list(JOIN tail "\n  | " tail)
  message(FATAL_ERROR "  | ${tail}\n${INPUT} failed (${result}); the log is ${LOG}")
endif()

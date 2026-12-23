# The smoke target: tests/smoke/smoke.scm run as a script by both
# programs, in a scratch folder (a few seconds).
#   cmake -D BIN=<bin> -D SOURCE=<tests/smoke> -D WORK=<dir> -P smoke.cmake

cmake_minimum_required(VERSION 3.21)

file(REMOVE_RECURSE "${WORK}")
file(MAKE_DIRECTORY "${WORK}")
set(ENV{APPDATA} "${WORK}")
set(ENV{MITSCHEME_REPL_HISTORY} "${WORK}/history")
set(ENV{MITSCHEME_REPL_SETTINGS} "${WORK}/settings.scm")
foreach(run "mit-scheme;plain" "mechanics;mechanics")
  list(GET run 0 program)
  list(GET run 1 argument)
  execute_process(
    COMMAND "${BIN}/${program}.exe" "${SOURCE}/smoke.scm" ${argument}
    WORKING_DIRECTORY "${WORK}"
    OUTPUT_VARIABLE output ERROR_VARIABLE output
    RESULT_VARIABLE result)
  string(REGEX MATCHALL "ok [^\n]*" passed "${output}")
  list(LENGTH passed n)
  if(NOT result STREQUAL "0")
    message(FATAL_ERROR "${program} failed (${result}) after ${n} checks:\n${output}")
  endif()
  message("${program}: ${n} checks passed")
endforeach()

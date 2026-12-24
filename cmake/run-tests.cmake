# MIT's test suite (tests/check.scm), run from a fresh copy of tests/ so
# that every run compiles the tests again and the sources stay clean:
#   cmake -D PROGRAM=mit-scheme.exe -D LIBRARY=<lib> -D SOURCE=<tests>
#         -D WORK=<dir> -D LOG=file [-D EXPECTED_FAILURES=a;b]
#         -P run-tests.cmake
# It fails if a test fails that is not in EXPECTED_FAILURES.  With the
# environment variable TEST (e.g. runtime/test-string), just that test.

cmake_minimum_required(VERSION 3.21)

file(REMOVE_RECURSE "${WORK}")
file(COPY "${SOURCE}/" DESTINATION "${WORK}")
file(WRITE "${WORK}/run.scm" "(load \"check.scm\")\n")

# Shorter runs of the slow tests.
set(ENV{FAST} y)
set(scratch "${WORK}/scratch")
file(MAKE_DIRECTORY "${scratch}")
set(ENV{APPDATA} "${scratch}")
# Temporary files here, not in %TEMP%: another build's tests may run at once.
foreach(name TMPDIR TEMP TMP)
  set(ENV{${name}} "${scratch}")
endforeach()
set(ENV{MITSCHEME_REPL_HISTORY} "${scratch}/history")
set(ENV{MITSCHEME_REPL_SETTINGS} "${scratch}/settings.scm")

execute_process(
  COMMAND "${PROGRAM}" --library "${LIBRARY}" --band all.com --no-init-file
  WORKING_DIRECTORY "${WORK}"
  INPUT_FILE "${WORK}/run.scm"
  OUTPUT_FILE "${LOG}"
  ERROR_FILE "${LOG}")

file(STRINGS "${LOG}" passed REGEX "^PASSED: ")
file(STRINGS "${LOG}" failed REGEX "^FAILED: ")
list(LENGTH passed n_passed)
list(LENGTH failed n_failed)
math(EXPR total "${n_passed} + ${n_failed}")
message("${n_passed} of ${total} test files passed (log: ${LOG})")
set(unexpected)
foreach(line IN LISTS failed)
  string(REGEX REPLACE "^FAILED: *" "" name "${line}")
  set(note "")
  foreach(expected IN LISTS EXPECTED_FAILURES)
    if(name MATCHES "${expected}")
      set(note " (expected)")
    endif()
  endforeach()
  if(note STREQUAL "")
    list(APPEND unexpected "${name}")
  endif()
  message("  failed: ${name}${note}")
endforeach()
if(total EQUAL 0)
  message(FATAL_ERROR "The tests did not run; see ${LOG}")
endif()
if(unexpected)
  message(FATAL_ERROR "Unexpected failures: ${unexpected}")
endif()

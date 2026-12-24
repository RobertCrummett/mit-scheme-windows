# The bench target: start-up times (the median of 9 runs of each program
# typing (exit)), then tests/bench/bench.scm with mechanics, on a desktop
# of its own so that its plot is out of sight.  Writes bench.txt.
#   cmake -D BIN=<bin> -D PTYTEST=ptytest.exe -D SOURCE=<tests/bench>
#         -D WORK=<dir> -P bench.cmake

cmake_minimum_required(VERSION 3.23)

file(REMOVE_RECURSE "${WORK}")
file(MAKE_DIRECTORY "${WORK}")
set(ENV{APPDATA} "${WORK}")
# Temporary files here, not in %TEMP%: another build's tests may run at once.
foreach(name TMPDIR TEMP TMP)
  set(ENV{${name}} "${WORK}")
endforeach()
set(ENV{MITSCHEME_REPL_HISTORY} "${WORK}/history")
set(ENV{MITSCHEME_REPL_SETTINGS} "${WORK}/settings.scm")
file(WRITE "${WORK}/exit.scm" "(exit)\n")

function(now_ms out)
  string(TIMESTAMP s "%s")
  string(TIMESTAMP f "%f")
  math(EXPR ms "${s} * 1000 + ${f} / 1000")
  set(${out} ${ms} PARENT_SCOPE)
endfunction()

set(report "")
foreach(program mit-scheme mechanics)
  set(times)
  foreach(i RANGE 8)
    now_ms(t0)
    execute_process(COMMAND "${BIN}/${program}.exe" --no-init-file
      INPUT_FILE "${WORK}/exit.scm" OUTPUT_QUIET ERROR_QUIET
      WORKING_DIRECTORY "${WORK}")
    now_ms(t1)
    math(EXPR t "${t1} - ${t0}")
    list(APPEND times "${t}")
  endforeach()
  list(SORT times COMPARE NATURAL)
  list(GET times 4 median)
  string(APPEND report "startup-${program} ${median}\n")
endforeach()

file(COPY "${SOURCE}/bench.scm" DESTINATION "${WORK}")
file(WRITE "${WORK}/script.txt" "wait BENCH-DONE\n")
execute_process(
  COMMAND "${PTYTEST}" -t 300 -d mitbench "${WORK}/script.txt"
    "${BIN}/mechanics.exe" bench.scm
  WORKING_DIRECTORY "${WORK}" OUTPUT_FILE "${WORK}/bench.log"
  RESULT_VARIABLE result)
if(NOT EXISTS "${WORK}/bench-results.txt")
  message(FATAL_ERROR "bench.scm did not finish (${result}); see ${WORK}/bench.log")
endif()
file(READ "${WORK}/bench-results.txt" results)
string(REGEX MATCHALL "\\(\"[^\"]+\" \\. [0-9]+\\)" pairs "${results}")
foreach(pair IN LISTS pairs)
  string(REGEX REPLACE "\\(\"([^\"]+)\" \\. ([0-9]+)\\)" "\\1 \\2" line "${pair}")
  string(APPEND report "${line}\n")
endforeach()
file(WRITE "${WORK}/bench.txt" "${report}")
message("milliseconds:\n${report}(${WORK}/bench.txt; the plot: bench-plot.png)")

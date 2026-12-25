# The editors target: what SLIME (over SWANK), xscheme.el (--emacs) and
# the editors that use pipes (cmuscheme, Geiser, Conjure) get from both
# programs, checked without the editors by tests/editors/editors.py,
# conjure.py (Neovim's Conjure) and geiser.py (geiser-mit's requests), what
# SLY gets (over slynk), by sly.py, and what LSP clients get from --lsp, by
# lsp.py.  Each runs, and a failure names the one that failed.
#   cmake -D BIN=<bin> -D PTYTEST=ptytest.exe -D PYTHON=<python.exe>
#         -D SOURCE=<tests/editors> -D WORK=<dir> -P editors.cmake

cmake_minimum_required(VERSION 3.21)

if(NOT PYTHON OR NOT EXISTS "${PYTHON}")
  message("editors: skipped: it needs Python 3, which CMake did not find")
  return()
endif()
# REMOVE_RECURSE stops, without an error, at a folder a program still
# uses, as one left by an earlier run's check that timed out, and keeps
# what follows: the scripts would see that run's files.
file(REMOVE_RECURSE "${WORK}")
if(EXISTS "${WORK}")
  message(FATAL_ERROR "editors: cannot remove ${WORK}: a program, perhaps "
    "one left by an earlier run, is using it")
endif()
file(MAKE_DIRECTORY "${WORK}")
set(ENV{SICM_NO_X} 1)
foreach(name NO_COLOR TERM INSIDE_EMACS MITSCHEME_PLAIN_REPL MITSCHEME_REPL_TRACE)
  unset(ENV{${name}})
endforeach()

set(failed)
set(outputs)
foreach(script editors sly lsp conjure geiser)
  set(options)
  set(timeout 300)
  if(script STREQUAL "editors" OR script STREQUAL "sly")
    set(options --ptytest "${PTYTEST}")
    set(timeout 600)
  endif()
  file(MAKE_DIRECTORY "${WORK}/${script}")
  # Temporary files in the script's folder, not in %TEMP%: another
  # build's tests may run at once.
  foreach(name TMPDIR TEMP TMP)
    set(ENV{${name}} "${WORK}/${script}")
  endforeach()
  execute_process(
    COMMAND "${PYTHON}" -I -X utf8 "${SOURCE}/${script}.py" "${WORK}/${script}"
      "${BIN}/mit-scheme.exe" "${BIN}/mechanics.exe" ${options}
    WORKING_DIRECTORY "${WORK}/${script}" TIMEOUT ${timeout}
    OUTPUT_VARIABLE output ERROR_VARIABLE output RESULT_VARIABLE result
    ENCODING UTF-8)
  string(STRIP "${output}" output)
  if(NOT result EQUAL 0)
    list(APPEND failed "${script}.py")
    string(APPEND outputs "${script}.py FAILED (${result}):\n${output}\n")
  else()
    string(APPEND outputs "${output}\n")
  endif()
endforeach()
string(STRIP "${outputs}" outputs)
if(failed)
  string(REPLACE ";" ", " failed "${failed}")
  message(FATAL_ERROR "${outputs}\nFailed: ${failed}")
endif()
message("${outputs}")

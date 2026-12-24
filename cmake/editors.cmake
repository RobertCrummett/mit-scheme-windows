# The editors target: what SLIME (over SWANK), xscheme.el (--emacs) and
# the editors that use pipes (cmuscheme, Geiser, Conjure) get from both
# programs, checked without the editors by tests/editors/editors.py, and
# what LSP clients get from --lsp, by tests/editors/lsp.py.
#   cmake -D BIN=<bin> -D PTYTEST=ptytest.exe -D PYTHON=<python.exe>
#         -D SOURCE=<tests/editors> -D WORK=<dir> -P editors.cmake

cmake_minimum_required(VERSION 3.21)

if(NOT PYTHON OR NOT EXISTS "${PYTHON}")
  message("editors: skipped: it needs Python 3, which CMake did not find")
  return()
endif()
file(REMOVE_RECURSE "${WORK}")
file(MAKE_DIRECTORY "${WORK}")
set(ENV{SICM_NO_X} 1)
foreach(name NO_COLOR TERM INSIDE_EMACS MITSCHEME_PLAIN_REPL MITSCHEME_REPL_TRACE)
  unset(ENV{${name}})
endforeach()

execute_process(
  COMMAND "${PYTHON}" -I -X utf8 "${SOURCE}/editors.py" "${WORK}"
    "${BIN}/mit-scheme.exe" "${BIN}/mechanics.exe" --ptytest "${PTYTEST}"
  WORKING_DIRECTORY "${WORK}" TIMEOUT 600
  OUTPUT_VARIABLE output ERROR_VARIABLE output RESULT_VARIABLE result
  ENCODING UTF-8)
execute_process(
  COMMAND "${PYTHON}" -I -X utf8 "${SOURCE}/lsp.py" "${WORK}"
    "${BIN}/mit-scheme.exe" "${BIN}/mechanics.exe"
  WORKING_DIRECTORY "${WORK}" TIMEOUT 300
  OUTPUT_VARIABLE lsp_output ERROR_VARIABLE lsp_output RESULT_VARIABLE lsp_result
  ENCODING UTF-8)
string(STRIP "${output}\n${lsp_output}" output)
if(NOT result EQUAL 0 OR NOT lsp_result EQUAL 0)
  message(FATAL_ERROR "${output}")
endif()
message("${output}")

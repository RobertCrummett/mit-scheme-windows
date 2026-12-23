# The package target: the zip to publish, with the two programs, the
# README (which names the source, as the GPL asks) and the licences.
#   cmake -D BIN=<bin> -D SOURCE=<repository> -D OUTPUT=<dir> -P package.cmake

cmake_minimum_required(VERSION 3.21)

set(name mit-scheme-12.1-windows-x86-64)
set(dir "${OUTPUT}/${name}")
file(REMOVE_RECURSE "${dir}")
file(MAKE_DIRECTORY "${dir}")
file(COPY "${BIN}/mit-scheme.exe" "${BIN}/mechanics.exe" DESTINATION "${dir}")
execute_process(COMMAND git -C "${SOURCE}" describe --always --dirty
  OUTPUT_VARIABLE commit OUTPUT_STRIP_TRAILING_WHITESPACE ERROR_QUIET)
set(SOURCE_URL "https://github.com/RobertCrummett/mit-scheme-windows")
if(commit)
  string(APPEND SOURCE_URL " (commit ${commit})")
endif()
file(READ "${SOURCE}/src/package-README.txt" readme)
string(REPLACE "@SOURCE@" "${SOURCE_URL}" readme "${readme}")
file(WRITE "${dir}/README.txt" "${readme}")
file(COPY_FILE "${SOURCE}/COPYING" "${dir}/COPYING.txt")
file(COPY_FILE "${SOURCE}/src/scmutils/COPYING" "${dir}/COPYING-scmutils.txt")
file(REMOVE "${OUTPUT}/${name}.zip")
execute_process(
  COMMAND ${CMAKE_COMMAND} -E tar cf "${name}.zip" --format=zip "${name}"
  WORKING_DIRECTORY "${OUTPUT}" RESULT_VARIABLE result)
if(NOT result EQUAL 0)
  message(FATAL_ERROR "Could not make ${OUTPUT}/${name}.zip")
endif()
file(SIZE "${OUTPUT}/${name}.zip" size)
math(EXPR mb "${size} / 1048576")
message("${OUTPUT}/${name}.zip (${mb} MB)")

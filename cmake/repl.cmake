# The repl target: the line editor, typed at in a pseudoconsole by
# ptytest (each tests/repl/*.txt is its script), then checked against
# the screen it left; and the REPL with piped input, which stays plain.
#   cmake -D BIN=<bin> -D PTYTEST=ptytest.exe -D SOURCE=<tests/repl>
#         -D WORK=<dir> -P repl.cmake
#
# Besides ptytest's directives, a script's comments can hold:
#   #program mechanics   run mechanics.exe (not mit-scheme.exe)
#   #rows N              a window N rows high (else 60), 100 columns wide
#   #env NAME=VALUE      set an environment variable
#   #take ADDRESS        take the megabyte at ADDRESS (hexadecimal) in the
#                        program's process before it starts (ptytest -a)
#   #settings TEXT       a line of the REPL settings file (else empty)
#   #> TEXT              a line of the screen: consecutive #> lines must
#                        be consecutive lines of the screen, as text
#   #= REGEX             the screen, with colours as {SGR}, matches REGEX
#   #! REGEX             ... does not match REGEX
#   #trace= REGEX        the editor's trace (MITSCHEME_REPL_TRACE) matches
#   #trace! REGEX        ... does not match REGEX
#   #pty= REGEX          ptytest's log (-l) of what was sent and of each
#                        piece the pseudoconsole sent back matches REGEX
#   #pty! REGEX          ... does not match REGEX
# In a REGEX, \n is a line break; the screen starts with one.

cmake_minimum_required(VERSION 3.21)

file(REMOVE_RECURSE "${WORK}")
file(MAKE_DIRECTORY "${WORK}")
# The files that scripts load, and a folder named in capitals (case.txt).
file(GLOB loaded "${SOURCE}/*.scm")
file(COPY ${loaded} "${SOURCE}/CaseTest" DESTINATION "${WORK}")
set(ENV{APPDATA} "${WORK}")
set(ENV{SICM_NO_X} 1)
# Temporary files here, not in %TEMP%: another build's tests may run at once.
foreach(name TMPDIR TEMP TMP)
  set(ENV{${name}} "${WORK}")
endforeach()
# As a user's console has them, whatever this shell has: conhost, not
# Windows Terminal or WezTerm (a test sets those with #env).
foreach(name NO_COLOR TERM MITSCHEME_PLAIN_REPL MITSCHEME_REPL_TRACE
    WT_SESSION WEZTERM_PANE TERM_PROGRAM)
  unset(ENV{${name}})
endforeach()

string(TIMESTAMP start "%s")

# TEXT's first line into LINE, the rest back into TEXT (no lists, which
# would split lines at semicolons).
macro(pop_line text line)
  string(FIND "${${text}}" "\n" nl)
  if(nl EQUAL -1)
    set(${line} "${${text}}")
    set(${text} "")
  else()
    string(SUBSTRING "${${text}}" 0 ${nl} ${line})
    math(EXPR nl "${nl} + 1")
    string(SUBSTRING "${${text}}" ${nl} -1 ${text})
  endif()
endmacro()

set(failures "")
file(GLOB scripts "${SOURCE}/*.txt")
foreach(script IN LISTS scripts)
  get_filename_component(name "${script}" NAME_WE)
  file(READ "${script}" text)
  string(REPLACE "\r\n" "\n" text "${text}")

  set(program mit-scheme)
  set(rows 60)
  set(settings "")
  set(envs "")
  set(take "")
  set(checks "")
  while(NOT text STREQUAL "")
    pop_line(text line)
    if(line MATCHES "^#program (.*)$")
      set(program "${CMAKE_MATCH_1}")
    elseif(line MATCHES "^#rows ([0-9]+)$")
      set(rows "${CMAKE_MATCH_1}")
    elseif(line MATCHES "^#env ([^=]*)=(.*)$")
      set(ENV{${CMAKE_MATCH_1}} "${CMAKE_MATCH_2}")
      string(APPEND envs "${CMAKE_MATCH_1}\n")
    elseif(line MATCHES "^#take ([0-9a-fA-F]+)$")
      set(take -a "${CMAKE_MATCH_1}")
    elseif(line MATCHES "^#settings (.*)$")
      string(APPEND settings "${CMAKE_MATCH_1}\n")
    elseif(line MATCHES "^#([>=!]|trace[=!]|pty[=!])")
      string(APPEND checks "${line}\n")
    endif()
  endwhile()
  file(REMOVE "${WORK}/${name}.trace")
  if(checks MATCHES "#trace")
    set(ENV{MITSCHEME_REPL_TRACE} "${WORK}/${name}.trace")
  endif()
  set(log "")
  if(checks MATCHES "#pty")
    set(log -l "${WORK}/${name}.pty")
  endif()
  file(WRITE "${WORK}/${name}-settings.scm" "${settings}")
  set(ENV{MITSCHEME_REPL_SETTINGS} "${WORK}/${name}-settings.scm")
  set(ENV{MITSCHEME_REPL_HISTORY} "${WORK}/${name}-history")

  execute_process(
    COMMAND "${PTYTEST}" -s -c 100 -r ${rows} -t 30 -d mitscheme-repl-test
      ${take} ${log} "${script}" "${BIN}/${program}.exe"
    WORKING_DIRECTORY "${WORK}"
    OUTPUT_VARIABLE screen ERROR_VARIABLE errors ENCODING UTF-8
    RESULT_VARIABLE result)
  unset(ENV{MITSCHEME_REPL_TRACE})
  set(trace "")
  if(EXISTS "${WORK}/${name}.trace")
    file(READ "${WORK}/${name}.trace" trace)
    string(REPLACE "\r\n" "\n" trace "\n${trace}")
  endif()
  set(pty "")
  if(NOT log STREQUAL "")
    file(READ "${WORK}/${name}.pty" pty)
    set(pty "\n${pty}")
  endif()
  while(NOT envs STREQUAL "")
    pop_line(envs env)
    unset(ENV{${env}})
  endwhile()
  file(WRITE "${WORK}/${name}.screen" "${screen}")
  string(REGEX REPLACE "\n$" "" screen "${screen}")
  set(screen "\n${screen}")
  string(REGEX REPLACE "{[0-9;]*}" "" plain "${screen}")

  set(failed "")
  if(NOT result STREQUAL "0")
    string(REGEX REPLACE "ptytest: exit code [0-9]+" "" errors "${errors}")
    string(STRIP "${errors}" errors)
    string(APPEND failed "  exit ${result}: ${errors}\n")
  endif()
  # The checks, with a block of #> lines ending at the next other line.
  set(block "")
  string(APPEND checks "#end\n")
  while(NOT checks STREQUAL "")
    pop_line(checks check)
    if(check MATCHES "^#> ?(.*)$")
      string(REGEX REPLACE " +$" "" line "${CMAKE_MATCH_1}")
      string(APPEND block "${line}\n")
      continue()
    endif()
    if(NOT block STREQUAL "")
      string(FIND "${plain}\n" "\n${block}" at)
      if(at EQUAL -1)
        # Which line is missing, if one is.
        set(lines "${block}")
        set(missing "")
        while(missing STREQUAL "" AND NOT lines STREQUAL "")
          pop_line(lines line)
          string(FIND "${plain}\n" "\n${line}\n" at)
          if(at EQUAL -1)
            set(missing "${line}")
          endif()
        endwhile()
        if(missing STREQUAL "")
          string(APPEND failed "  these lines are not together on the screen:\n${block}")
        else()
          string(APPEND failed "  no line on the screen is: ${missing}\n")
        endif()
      endif()
      set(block "")
    endif()
    if(check MATCHES "^#([=!]) (.*)$")
      set(kind "${CMAKE_MATCH_1}")
      set(written "${CMAKE_MATCH_2}")
      string(REPLACE "\\n" "\n" regex "${written}")
      if(screen MATCHES "${regex}")
        set(matched 1)
      else()
        set(matched 0)
      endif()
      if(kind STREQUAL "=" AND NOT matched)
        string(APPEND failed "  the screen does not match: ${written}\n")
      elseif(kind STREQUAL "!" AND matched)
        string(APPEND failed "  the screen matches: ${written}\n")
      endif()
    elseif(check MATCHES "^#(trace|pty)([=!]) (.*)$")
      set(kind "${CMAKE_MATCH_2}")
      set(written "${CMAKE_MATCH_3}")
      if(CMAKE_MATCH_1 STREQUAL "trace")
        set(logged "${trace}")
        set(what "the trace")
      else()
        set(logged "${pty}")
        set(what "the pseudoconsole's log")
      endif()
      string(REPLACE "\\n" "\n" regex "${written}")
      if(logged MATCHES "${regex}")
        set(matched 1)
      else()
        set(matched 0)
      endif()
      if(kind STREQUAL "=" AND NOT matched)
        string(APPEND failed "  ${what} does not match: ${written}\n")
      elseif(kind STREQUAL "!" AND matched)
        string(APPEND failed "  ${what} matches: ${written}\n")
      endif()
    endif()
  endwhile()
  if(failed STREQUAL "")
    message("repl ${name}: ok")
  else()
    message("repl ${name}: FAILED (the screen: ${WORK}/${name}.screen)\n${failed}")
    string(APPEND failures " ${name}")
  endif()
endforeach()

# Piped input and output: no editor, so no colours, whatever the
# settings say, in the debugger too.
file(WRITE "${WORK}/piped.scm"
  "(display \"piped\")\n(squar 2)\n(debug)\nuhq(exit)\n")
file(WRITE "${WORK}/piped-settings.scm" "(colors #t)\n")
set(ENV{MITSCHEME_REPL_SETTINGS} "${WORK}/piped-settings.scm")
execute_process(
  COMMAND "${BIN}/mechanics.exe" INPUT_FILE "${WORK}/piped.scm"
  WORKING_DIRECTORY "${WORK}" TIMEOUT 60
  OUTPUT_VARIABLE output ERROR_VARIABLE output ENCODING UTF-8)
string(ASCII 27 escape)
string(FIND "${output}" "${escape}" at)
if(output MATCHES "piped" AND output MATCHES "debug> u\nSubproblem level: 1"
   AND at EQUAL -1)
  message("repl piped: ok")
else()
  message("repl piped: FAILED: escapes, or no output:\n${output}")
  string(APPEND failures " piped")
endif()

string(TIMESTAMP end "%s")
math(EXPR seconds "${end} - ${start}")
if(NOT failures STREQUAL "")
  message(FATAL_ERROR "REPL tests failed:${failures}")
endif()
message("repl: all passed (${seconds} s)")

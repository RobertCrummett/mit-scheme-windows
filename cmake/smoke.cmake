# The smoke target: tests/smoke/smoke.scm run as a script by both
# programs, then the messages for mistakes, in a scratch folder (a few
# seconds).
#   cmake -D BIN=<bin> -D SOURCE=<tests/smoke> -D WORK=<dir> -P smoke.cmake

cmake_minimum_required(VERSION 3.21)

file(REMOVE_RECURSE "${WORK}")
file(MAKE_DIRECTORY "${WORK}")
set(ENV{APPDATA} "${WORK}")
# Temporary files here, not in %TEMP%: another build's tests may run at once.
foreach(name TMPDIR TEMP TMP)
  set(ENV{${name}} "${WORK}")
endforeach()
set(ENV{MITSCHEME_REPL_HISTORY} "${WORK}/history")
set(ENV{MITSCHEME_REPL_SETTINGS} "${WORK}/settings.scm")
# Graphics windows are never made, only their pictures (tests/smoke/graphics.scm).
set(ENV{MITSCHEME_GRAPHICS_HIDDEN} 1)
foreach(run "mit-scheme;plain" "mechanics;mechanics")
  list(GET run 0 program)
  list(GET run 1 argument)
  execute_process(
    COMMAND "${BIN}/${program}.exe" "${SOURCE}/smoke.scm" ${argument}
    WORKING_DIRECTORY "${WORK}"
    OUTPUT_VARIABLE output ERROR_VARIABLE output ENCODING UTF-8
    RESULT_VARIABLE result)
  string(REGEX MATCHALL "ok [^\n]*" passed "${output}")
  list(LENGTH passed n)
  if(NOT result STREQUAL "0")
    message(FATAL_ERROR "${program} failed (${result}) after ${n} checks:\n${output}")
  endif()
  message("${program}: ${n} checks passed")
endforeach()

# Mistakes: each gives the program's exit code and all its output (a
# regular expression; output to the console's error port included).
#   message(<program> "<arguments>" <stdin text or -> <exit code> <output>)
# <program> is mit-scheme or mechanics, or a path to one.
set(checked 0)
function(message_check program arguments input code expected)
  separate_arguments(arguments WINDOWS_COMMAND "${arguments}")
  set(input_file)
  if(NOT input STREQUAL "-")
    file(WRITE "${WORK}/input.scm" "${input}")
    set(input_file INPUT_FILE "${WORK}/input.scm")
  endif()
  set(command "${BIN}/${program}.exe")
  if(program MATCHES "/")
    set(command "${program}")
  endif()
  execute_process(
    COMMAND "${command}" ${arguments}
    WORKING_DIRECTORY "${WORK}"
    ${input_file}
    OUTPUT_VARIABLE output ERROR_VARIABLE output
    ENCODING UTF-8	# as the programs write it, whatever the console's code page
    RESULT_VARIABLE result)
  string(REPLACE "\r\n" "\n" output "${output}")
  if(NOT result STREQUAL "${code}" OR NOT output MATCHES "^${expected}$")
    message(FATAL_ERROR "${program} ${arguments}: exit ${result} (wanted ${code}), and the output\n${output}\ndoesn't match\n${expected}")
  endif()
  math(EXPR n "${checked} + 1")
  set(checked ${n} PARENT_SCOPE)
endfunction()

file(WRITE "${WORK}/notaband.com" "This is not a band.\n")
foreach(file error loads loaded unbound lines deep unwind attributes names)
  file(COPY "${SOURCE}/${file}.scm" DESTINATION "${WORK}")
endforeach()
# A script's name as given: drive, capitals and spaces kept.
file(MAKE_DIRECTORY "${WORK}/Sub Dir")
file(COPY_FILE "${SOURCE}/error.scm" "${WORK}/Sub Dir/Error Case.scm")
file(TO_NATIVE_PATH "${WORK}/Sub Dir/Error Case.scm" typed)
string(REGEX REPLACE "([][+.*()^$?|\\])" "\\\\\\1" typed-regex "${typed}")
set(car-error "The object 1, passed as the first argument to car, is not the correct type\\.")

# The command line
message_check(mit-scheme "--no-init" - 1
  "mit-scheme: unknown option --no-init; did you mean --no-init-file\\? \\(see mit-scheme --help\\)\n")
message_check(mechanics "--hepa 100" - 1
  "mechanics: unknown option --hepa; did you mean --heap\\? \\(see mechanics --help\\)\n")
message_check(mit-scheme "--load error.scm --heap 100" - 1
  "mit-scheme: --heap must come before --load \\(see mit-scheme --help\\)\n")
message_check(mit-scheme "--no-init-file error.scm" - 1
  "mit-scheme: unexpected argument error.scm \\(a file to run comes first; see mit-scheme --help\\)\n")
message_check(mit-scheme "--help" - 0
  "Usage: mit-scheme \\[OPTION \\.\\.\\.\\] \\[FILE \\[ARG \\.\\.\\.\\]\\]\n.*\nIn the REPL, \\(help\\) shows ways to explore: [^\n]*\n")
message_check(mechanics "--help" - 0 "Usage: mechanics .*\n")
foreach(program mit-scheme mechanics)
  message_check(${program} "--version" - 0
    "MIT/GNU Scheme 12\\.1, with scmutils 20230902 \\(as mechanics\\), for Windows on x86-64\n")
endforeach()
# Startup
message_check(mit-scheme "--band nosuch.com" - 1
  "mit-scheme: --band nosuch.com: no such file\\.\n")
message_check(mit-scheme "--band notaband.com" - 1
  "mit-scheme: notaband.com: not a band \\(a \\.com file made by disk-save\\)\\.\n")
message_check(mit-scheme "--heap 10" - 1
  "mit-scheme: --heap 10 is too small; use at least 100, or leave it out\\.\n")
message_check(mit-scheme "--heap lots" - 1 "mit-scheme: --heap lots: not a number\\.\n")
message_check(mit-scheme "--heap" - 1
  "mit-scheme: --heap needs a value \\(see mit-scheme --help\\)\\.\n")
message_check(mechanics "--heap 100 --quiet" "(display (length (iota 1000)))\n" 0 "1000")
message_check(mit-scheme "--heap 100 --quiet" "(define l (iota 1000000))\n" 14
  "mit-scheme: out of memory; try a larger --heap\\.\n")
# In the REPL, what to do, and the REPL goes on.
message_check(mit-scheme "--heap 100 --no-init-file"
  "(define l (iota 1000000))\n(display \"after\")\n" 0
  ".*\n;Aborting!: out of memory \\(for more, start Scheme with --heap 200000\\)\n.*after.*")
# In a script, as an abort there: its line.
file(WRITE "${WORK}/oom.scm" ";;; Too much for --heap 100:\n(define l (iota 1000000))\n")
message_check(mit-scheme "--heap 100 oom.scm" - 14
  "oom\\.scm:2: out of memory; try a larger --heap\\.\n")
# Environment variables, by names in any case, as Windows has them: also
# a name outside ASCII.
set(ENV{ΑΒΓ_SMOKE} "καλή μέρα")
message_check(mit-scheme "--quiet"
  "(display (list (get-environment-variable \"αβγ_smoke\") (string? (get-environment-variable \"path\"))))\n"
  0 "\\(καλή μέρα #t\\)")
unset(ENV{ΑΒΓ_SMOKE})
# Both programs moved to a folder whose name has a space, Greek and an
# emoji, run by their full names and by names relative to the working
# folder: they read their bands from their own file, wherever it is.
set(moved "Ω δοκιμή 😀")
file(MAKE_DIRECTORY "${WORK}/${moved}")
foreach(program mit-scheme mechanics)
  file(CREATE_LINK "${BIN}/${program}.exe" "${WORK}/${moved}/${program}.exe"
    COPY_ON_ERROR)
endforeach()
set(cubed "(display (simplify ((D (lambda (x) (* x x x))) 'a)))\n")
message_check("${WORK}/${moved}/mit-scheme.exe" "--quiet" "(display (+ 1 2))\n" 0 "3")
message_check("${WORK}/${moved}/mechanics.exe" "--quiet" "${cubed}" 0
  "\\(\\* 3 \\(expt a 2\\)\\)")
message_check("${moved}/mit-scheme.exe" "--quiet" "(display (+ 1 2))\n" 0 "3")
message_check("${moved}/mechanics.exe" "--quiet" "${cubed}" 0
  "\\(\\* 3 \\(expt a 2\\)\\)")
# Run through a symbolic link in another folder, mechanics.exe finds
# mit-scheme.exe beside the file linked to, whatever the link is named.
# Windows lets only an administrator or Developer Mode make one.
file(MAKE_DIRECTORY "${WORK}/linked")
file(CREATE_LINK "${BIN}/mechanics.exe" "${WORK}/linked/mech.exe"
  RESULT linked SYMBOLIC)
set(unchecked)
if(linked STREQUAL "0")
  message_check("${WORK}/linked/mech.exe" "--quiet" "${cubed}" 0
    "\\(\\* 3 \\(expt a 2\\)\\)")
else()
  set(unchecked " (symbolic links not checked: Windows makes them only for an administrator or in Developer Mode)")
endif()
# Copied alone, it says what it needs.
file(MAKE_DIRECTORY "${WORK}/alone")
file(COPY_FILE "${BIN}/mechanics.exe" "${WORK}/alone/mechanics.exe")
message_check("${WORK}/alone/mechanics.exe" "--quiet" - 1
  "mechanics: can't find mechanics\\.com, the default for --band: mechanics\\.exe needs mit-scheme\\.exe beside it, in [^\n]*\\\\alone\\.\n")
# Scripts, and batch mode
# A script that can't be loaded is a mistake in the command line: 1.
message_check(mit-scheme "nosuch.scm" - 1
  "mit-scheme: can't find nosuch\\.scm: file does not exist\\.\n")
# But a file that it loads, not there, is an error in it: 14.
file(WRITE "${WORK}/loads-missing.scm" ";;; Loads a file that is not there.\n(load \"nosuch-inner.scm\")\n")
message_check(mit-scheme "loads-missing.scm" - 14
  "loads-missing\\.scm:2: Unable to find file \"nosuch-inner\\.scm\" because: File does not exist\\.\n")
# The line where it happened, in a procedure that a file defines.
message_check(mit-scheme "error.scm" - 14 "error\\.scm:4: ${car-error}\n")
message_check(mit-scheme "\"${typed}\"" - 14 "${typed-regex}:4: ${car-error}\n")
message_check(mit-scheme "loads.scm" - 14 "loaded\\.scm:4: ${car-error}\n")
message_check(mit-scheme "lines.scm" - 14 "lines\\.scm:9: ${car-error}\n")
message_check(mit-scheme "attributes.scm" - 0 "#t")
# A form not closed: where it starts, also the first form, which is read
# to see whether the file is R7RS.
file(WRITE "${WORK}/unclosed.scm" "(display \"hi\")\n(newline\n")
message_check(mit-scheme "unclosed.scm" - 14
  "hi\nunclosed\\.scm:2: Premature EOF: the form that starts here is not closed\n")
file(WRITE "${WORK}/unclosed-first.scm" ";;; Not closed:\n(display \"hi\"\n")
message_check(mit-scheme "unclosed-first.scm" - 14
  "unclosed-first\\.scm:2: Premature EOF: the form that starts here is not closed\n")
message_check(mit-scheme "deep.scm" - 14
  "deep\\.scm:3: Aborting!: maximum recursion depth exceeded\n")
# And in batch mode with input from a file, which then ends, as for an
# error: the line of the form if a file was being loaded.
message_check(mit-scheme "--quiet"
  "(define (f n) (+ 1 (f n)))\n(f 0)\n(display \"after\")\n" 14
  "mit-scheme: Aborting!: maximum recursion depth exceeded\n")
message_check(mit-scheme "--quiet" "(load \"deep.scm\")\n(display \"after\")\n" 14
  "\n;Loading \"deep\\.scm\"\\.\\.\\.[^\n]*\ndeep\\.scm:3: Aborting!: maximum recursion depth exceeded\n")
# Also when the code blocks interrupts as it runs and as it unwinds,
# which on the full stack would signal the overflow again: the after
# thunk runs once the stack is empty.
message_check(mit-scheme "unwind.scm" - 14
  "unwind\\.scm:4: Aborting!: maximum recursion depth exceeded\n")
message_check(mit-scheme "--quiet" "(load \"unwind.scm\")\n" 14
  "\n;Loading \"unwind\\.scm\"\\.\\.\\.[^\n]*\nunwind\\.scm:4: Aborting!: maximum recursion depth exceeded\n")
message_check(mit-scheme "--quiet --args a b --eval \"(begin (display (command-line-arguments)) (exit))\"" "(exit 7)\n" 0
  "\\(a b\\)")
message_check(mechanics "unbound.scm" - 14
  "unbound\\.scm:3: Unbound variable: lagrange-equations; did you mean Lagrange-equations or Lagrange-equations-1\\?\n")
message_check(mit-scheme "--quiet" "(display \"before\")\n(car 1)\n(display \"after\")\n" 14
  "before\nmit-scheme: ${car-error}\n")
message_check(mit-scheme "--quiet" "(load \"loaded.scm\")\n(first-of 1)\n" 14
  "\n;Loading \"loaded\\.scm\"\\.\\.\\. done\nloaded\\.scm:4: ${car-error}\n")
# With --debug, the REPL takes the error or the abort, with no banner for
# a script, and reads the input.
message_check(mit-scheme "--debug error.scm" "(display \"typed\")\n(exit 0)\n" 0
  "\n;${car-error}\n;at error\\.scm:4\n;Use \\(restart 1\\) [^\n]*\n\n2 error> .*typed.*")
message_check(mit-scheme "--debug deep.scm" "(display \"typed\")\n" 0
  "\n;Aborting!: maximum recursion depth exceeded\n?typed")
message_check(mit-scheme "--quiet --debug" "(car 1)\n(display \"after\")\n" 14
  ".*;${car-error}\n.*\n2 error> .*after.*")
# Output to a closed pipe, as in "mit-scheme forever.scm | head -1": the
# writer ends at once and quietly, with 141, as a shell reports SIGPIPE.
# The second program is head -1.
file(WRITE "${WORK}/forever.scm"
  ";;; Writes lines without end.\n(let loop ((i 0))\n  (write-line i)\n  (loop (+ i 1)))\n")
execute_process(
  COMMAND "${BIN}/mit-scheme.exe" forever.scm
  COMMAND "${BIN}/mit-scheme.exe" --quiet
    --eval "(begin (write-string (read-line)) (newline) (exit 0))"
  WORKING_DIRECTORY "${WORK}"
  OUTPUT_VARIABLE output ERROR_VARIABLE errors
  RESULTS_VARIABLE results TIMEOUT 60)
if(NOT results STREQUAL "141;0" OR NOT output MATCHES "^0\r?\n$" OR NOT errors STREQUAL "")
  message(FATAL_ERROR "mit-scheme forever.scm | head -1: exits ${results} (wanted 141;0), output\n${output}\nerrors\n${errors}")
endif()
math(EXPR checked "${checked} + 1")
# File names as Windows shows them, with single backslashes: as typed
# from the working folder, and whole (with the drive) outside it.
file(MAKE_DIRECTORY "${WORK}/CaseTest")
file(WRITE "${WORK}/CaseTest/MyFile.scm" "(define (f x)\n  (car x))\n(f 5)\n")
# Its whole name, with the drive in capitals, as a regular expression.
file(TO_NATIVE_PATH "${WORK}/CaseTest/MyFile.scm" case-file)
string(SUBSTRING "${case-file}" 0 1 drive)
string(SUBSTRING "${case-file}" 1 -1 rest)
string(TOUPPER "${drive}" drive)
set(case-file "${drive}${rest}")
string(REGEX REPLACE "([][+.*()^$?|\\])" "\\\\\\1" case-regex "${case-file}")
set(car-5 "The object 5, passed as the first argument to car, is not the correct type\\.")
message_check(mit-scheme "--no-init-file" "(load \"casetest/myfile\")\n" 14
  ".*\n;Loading \"casetest\\\\myfile\\.scm\"\\.\\.\\.\n;${car-5}\n;at casetest\\\\myfile\\.scm:2\n.*")
message_check(mit-scheme "--no-init-file"
  "(cd \"Sub Dir\")\n(load \"${WORK}/CaseTest/MyFile.scm\")\n" 14
  ".*\n;Loading \"${case-regex}\"\\.\\.\\.\n;${car-5}\n;at ${case-regex}:2\n.*")
message_check(mit-scheme "--no-init-file" "(open-input-file \"CaseTest/NoSuch.scm\")\n" 14
  ".*\n;Unable to open file \"[A-Z]:(\\\\[^\\\\\"\n]+)+\\\\CaseTest\\\\NoSuch\\.scm\" because: [^\n]*\n.*")
# What the line editor colours names as
message_check(mit-scheme "names.scm plain" - 0 "names ok")
message_check(mechanics "names.scm mechanics" - 0 "names ok")
# An error in code loaded from a file, and the debugger, plain: upstream's
# text and the lines of the code loaded
file(COPY "${SOURCE}/../repl/srcpos.scm" DESTINATION "${WORK}")
message_check(mit-scheme "--no-init-file"
  "(load \"srcpos.scm\")\n((L-free-rectangular 3) (vector 1))\n(debug)\nu\nl\nq\n(car 5)\n" 14
  ".*\n;The object 1, passed as the second argument to vector-ref, is not in the correct range\\.\n;at srcpos\\.scm:3\n;Use \\(restart 1\\) to return to level 1, or \\(restart\\) to choose from 2 options\\.\n.*\n3 debug> u\nSubproblem level: 1\nExpression \\(from stack\\):\n    \\(let \\(\\(vx \\(velocities local 0\\)\\) \\(vy <!>\\)\\)\n      \\(\\* 1/2 m \\(\\+ \\(square vx\\) \\(square vy\\)\\)\\)\\)\n subproblem being executed \\(marked by <!>\\):\n    \\(velocities local 1\\)\n at srcpos\\.scm:7\nEnvironment created by a LAMBDA special form\n\n applied to: \\(#\\(1\\)\\)\n.*\n3 debug> l\n\\(let [^\n]*\n  [^\n]*\n at srcpos\\.scm:6\n.*\n;The object 5, passed as the first argument to car, is not the correct type\\.\n;Use \\(restart 1\\) .*")
# The REPL; and (help), which has no value written after it.
message_check(mit-scheme "--no-init-file" "(fold-lft + 0 '(1 2))\n(help)\n" 14
  ".*\n;Unbound variable: fold-lft\n;Did you mean fold-left\\?\n;Use \\(restart 1\\) to return to level 1, or \\(restart\\) to choose from 3 options\\.\n.*\n\\(pp x\\) .*\n\\(exit\\) +leave; mit-scheme --help shows the options\n\n2 error> \nEnd of input stream reached\\.\n[^\n]+\n")
message("messages: ${checked} checks passed${unchecked}")

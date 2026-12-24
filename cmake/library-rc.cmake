# Write library.rc, the resource script that builds the library into
# mit-scheme.exe (src/microcode/ntembed.c): the bands, the debugging
# information of the code in them, the runtime's and scmutils' sources,
# and the load options.  Resource k is the k-th file named in the
# resource LIBRARY, a list of paths in the library, one to a line.
#   cmake -D LIBRARY=<lib> -D OUTPUT=library.rc -P library-rc.cmake

cmake_minimum_required(VERSION 3.21)

set(files all.com mechanics.com scmutils-sources.fasl runtime-sources.fasl
  optiondb.scm runtime/optiondb.com)
foreach(dir runtime sf compiler cref)
  file(GLOB_RECURSE bci RELATIVE "${LIBRARY}" "${LIBRARY}/${dir}/*.bci")
  list(APPEND files ${bci})
endforeach()
# The load option that is not in the bands.
foreach(dir sos)
  file(GLOB option RELATIVE "${LIBRARY}" "${LIBRARY}/${dir}/load.scm"
    "${LIBRARY}/${dir}/make.scm" "${LIBRARY}/${dir}/*-w32.pkd"
    "${LIBRARY}/${dir}/*.com")
  list(APPEND files ${option})
endforeach()

# The resource compilers read names in the ANSI code page, so the
# script names the files relative to its own folder, where the build
# runs them: a build folder named C:\Users\θ would not reach them.
get_filename_component(dir "${OUTPUT}" DIRECTORY)
file(RELATIVE_PATH library "${dir}" "${LIBRARY}")
list(JOIN files "\n" list)
file(WRITE "${dir}/library-files.txt" "${list}\n")
set(rc "LIBRARY RCDATA \"library-files.txt\"\n")
set(id 0)
foreach(file IN LISTS files)
  math(EXPR id "${id} + 1")
  string(APPEND rc "${id} RCDATA \"${library}/${file}\"\n")
endforeach()
file(WRITE "${OUTPUT}" "${rc}")

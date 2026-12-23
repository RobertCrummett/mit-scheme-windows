# Write library.rc, the resource script that builds the library into
# mit-scheme.exe (microcode/ntembed.c): the bands, the debugging
# information of the code in them, scmutils' sources and the load
# options.  Resource k
# is the k-th file named in the resource LIBRARY, a list of paths in the
# library, one to a line.
#   cmake -D LIBRARY=<lib> -D OUTPUT=library.rc -P library-rc.cmake

cmake_minimum_required(VERSION 3.21)

set(files all.com mechanics.com scmutils-sources.fasl
  optiondb.scm runtime/optiondb.com)
foreach(dir runtime sf compiler cref)
  file(GLOB_RECURSE bci RELATIVE "${LIBRARY}" "${LIBRARY}/${dir}/*.bci")
  list(APPEND files ${bci})
endforeach()
# The load options that are not in the bands.
foreach(dir star-parser sos xml ssp ffi)
  file(GLOB option RELATIVE "${LIBRARY}" "${LIBRARY}/${dir}/load.scm"
    "${LIBRARY}/${dir}/make.scm" "${LIBRARY}/${dir}/*-w32.pkd"
    "${LIBRARY}/${dir}/*.com")
  list(APPEND files ${option})
endforeach()

get_filename_component(dir "${OUTPUT}" DIRECTORY)
set(index "${dir}/library-files.txt")
list(JOIN files "\n" list)
file(WRITE "${index}" "${list}\n")
set(rc "LIBRARY RCDATA \"${index}\"\n")
set(id 0)
foreach(file IN LISTS files)
  math(EXPR id "${id} + 1")
  string(APPEND rc "${id} RCDATA \"${LIBRARY}/${file}\"\n")
endforeach()
file(WRITE "${OUTPUT}" "${rc}")

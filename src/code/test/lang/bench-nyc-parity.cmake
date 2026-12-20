# Recompile the C half of real benchmark fixtures with NYC -O2 and -O3.
# No duplicate benchmark source: extract the exact `source c` heredoc from the
# canonical .nshape, and check its checksum against host C and the fixture's
# pinned answer. A successful process exit alone is not sufficient here.
if(NOT NYC OR NOT CC OR NOT NYTRIX_ROOT OR NOT BINARY_DIR)
  message(FATAL_ERROR "Need NYC, CC, NYTRIX_ROOT and BINARY_DIR")
endif()
file(MAKE_DIRECTORY "${BINARY_DIR}")

foreach(case IN ITEMS imagick dgemm)
  if(case STREQUAL "imagick")
    set(shape "${NYTRIX_ROOT}/etc/labs/tests/bench/graphics/imagick.nshape")
    set(expected "2069072")
  else()
    set(shape "${NYTRIX_ROOT}/etc/labs/tests/bench/numeric/dgemm.nshape")
    set(expected "1")
  endif()
  file(READ "${shape}" shape_text)
  set(marker "source c <<'C'\n")
  string(FIND "${shape_text}" "${marker}" start)
  if(start EQUAL -1)
    message(FATAL_ERROR "No C source in ${shape}")
  endif()
  string(LENGTH "${marker}" marker_length)
  math(EXPR start "${start} + ${marker_length}")
  string(SUBSTRING "${shape_text}" ${start} -1 rest)
  string(FIND "${rest}" "\nC\n" finish)
  if(finish EQUAL -1)
    message(FATAL_ERROR "Missing C heredoc terminator in ${shape}")
  endif()
  string(SUBSTRING "${rest}" 0 ${finish} source_text)
  set(source "${BINARY_DIR}/${case}.c")
  file(WRITE "${source}" "${source_text}\n")

  set(host "${BINARY_DIR}/${case}-host")
  file(REMOVE "${host}")
  execute_process(COMMAND "${CC}" -O3 "${source}" -o "${host}"
    RESULT_VARIABLE status ERROR_VARIABLE stderr TIMEOUT 30)
  if(NOT "${status}" STREQUAL "0")
    message(FATAL_ERROR "${case} host compile: ${status} ${stderr}")
  endif()
  execute_process(COMMAND "${host}" RESULT_VARIABLE status
    OUTPUT_VARIABLE stdout ERROR_VARIABLE stderr TIMEOUT 15)
  if(NOT "${status}" STREQUAL "0" OR
     NOT stdout MATCHES "(^|\n)checksum=${expected}(\n|$)")
    message(FATAL_ERROR "${case} host C checksum: ${status} ${stdout}${stderr}")
  endif()

  foreach(level IN ITEMS O2 O3)
    foreach(route IN ITEMS assembly direct machine)
      set(compiler "${NYC}")
      set(mode -c)
      set(flags)
      set(artifact "${BINARY_DIR}/${case}-${level}-${route}.o")
      if(route STREQUAL "assembly")
        set(mode -S)
        set(artifact "${BINARY_DIR}/${case}-${level}-${route}.s")
      elseif(route STREQUAL "direct")
        set(compiler "${CMAKE_COMMAND}" -E env NYC_NO_MACH_OBJECT=1 "${NYC}")
      else()
        set(compiler "${CMAKE_COMMAND}" -E env NYC_REQUIRE_MACH_OBJECT=1
          NYC_NO_MACH_OBJECT=0 "${NYC}")
        set(flags -fomit-frame-pointer)
      endif()
      set(program "${BINARY_DIR}/${case}-${level}-${route}")
      file(REMOVE "${artifact}" "${program}")
      execute_process(COMMAND ${compiler} "-${level}" ${flags} ${mode}
        "${source}" -o "${artifact}"
        RESULT_VARIABLE status ERROR_VARIABLE stderr TIMEOUT 30)
      if(NOT "${status}" STREQUAL "0")
        message(FATAL_ERROR "${case} NYC ${level} ${route} compile: ${status} ${stderr}")
      endif()
      execute_process(COMMAND "${CC}" "${artifact}" -o "${program}"
        RESULT_VARIABLE status ERROR_VARIABLE stderr TIMEOUT 30)
      if(NOT "${status}" STREQUAL "0")
        message(FATAL_ERROR "${case} NYC ${level} ${route} link: ${status} ${stderr}")
      endif()
      execute_process(COMMAND "${program}" RESULT_VARIABLE status
        OUTPUT_VARIABLE stdout ERROR_VARIABLE stderr TIMEOUT 15)
      if(NOT "${status}" STREQUAL "0" OR
         NOT stdout MATCHES "(^|\n)checksum=${expected}(\n|$)")
        message(FATAL_ERROR "${case} NYC ${level} ${route} checksum mismatch (expected ${expected}): "
          "${status} ${stdout}${stderr}")
      endif()
      message(STATUS "${case} NYC ${level} ${route} checksum=${expected} (host match)")
    endforeach()
  endforeach()
endforeach()

# Build (and optionally run) the standalone NYC C frontend benchmark probes.
#
#   cmake -DNYC=/path/to/nyc -DCC=clang -P src/code/test/lang/bench.cmake
#   cmake -DNYC=/path/to/nyc -DCC=clang -DPROBES=branch-misprediction -DRUN=ON \
#     -P src/code/test/lang/bench.cmake
#
# Probe names are source basenames without .c. With no PROBES argument, all
# top-level C files in c/benchmarks are built. RUN is opt-in. Every individual
# compiler, linker, and execution step has a 55-second ceiling.

get_filename_component(_lang_dir "${CMAKE_CURRENT_LIST_FILE}" DIRECTORY)
get_filename_component(_repo_root "${_lang_dir}/../../../.." ABSOLUTE)
set(_probe_dir "${_lang_dir}/c/benchmarks")
if(NOT DEFINED NYC OR NYC STREQUAL "")
  message(FATAL_ERROR "Set NYC to the nyc compiler executable")
endif()
if(NOT DEFINED CC OR CC STREQUAL "")
  set(CC cc)
endif()
if(NOT DEFINED BINARY_DIR OR BINARY_DIR STREQUAL "")
  set(BINARY_DIR "${_repo_root}/build/benchmarks/c-frontend")
endif()
file(MAKE_DIRECTORY "${BINARY_DIR}")

if(DEFINED PROBES AND NOT PROBES STREQUAL "")
  set(_probes ${PROBES})
else()
  file(GLOB _probe_sources LIST_DIRECTORIES false "${_probe_dir}/*.c")
  set(_probes)
  foreach(_source IN LISTS _probe_sources)
    get_filename_component(_probe "${_source}" NAME_WE)
    list(APPEND _probes "${_probe}")
  endforeach()
endif()

function(run_step label)
  execute_process(COMMAND ${ARGN}
    RESULT_VARIABLE _result OUTPUT_VARIABLE _stdout ERROR_VARIABLE _stderr
    TIMEOUT 55)
  if(NOT "${_result}" STREQUAL "0")
    message(FATAL_ERROR "${label} failed (${_result})\n${_stdout}\n${_stderr}")
  endif()
  if(NOT _stdout STREQUAL "")
    message(STATUS "${_stdout}")
  endif()
endfunction()

foreach(_probe IN LISTS _probes)
  set(_source "${_probe_dir}/${_probe}.c")
  if(NOT EXISTS "${_source}")
    message(FATAL_ERROR "Unknown benchmark probe '${_probe}'")
  endif()

  set(_ref "${BINARY_DIR}/${_probe}-cc")
  run_step("${_probe} host-C build"
    "${CC}" -O2 -pthread "${_source}" -o "${_ref}" -lm)

  set(_object "${BINARY_DIR}/${_probe}-nyc.o")
  set(_nyc "${BINARY_DIR}/${_probe}-nyc")
  run_step("${_probe} NYC compile" "${NYC}" -O2 -c "${_source}" -o "${_object}")
  run_step("${_probe} NYC link" "${CC}" -pthread "${_object}" -o "${_nyc}" -lm)
  message(STATUS "built ${_probe}: ${_ref} and ${_nyc}")
endforeach()

if(RUN)
  # Measure the reference clock separately for each compiler so cycle-based
  # rows never silently reuse a frequency measured from the other executable.
  set(_clock_source "${_probe_dir}/clock_estimate.c")
  set(_clock_cc "${BINARY_DIR}/clock-estimate-cc")
  set(_clock_nyc_obj "${BINARY_DIR}/clock-estimate-nyc.o")
  set(_clock_nyc "${BINARY_DIR}/clock-estimate-nyc")
  run_step("clock estimate host-C build"
    "${CC}" -O2 -pthread "${_clock_source}" -o "${_clock_cc}" -lm)
  run_step("clock estimate NYC compile"
    "${NYC}" -O2 -c "${_clock_source}" -o "${_clock_nyc_obj}")
  run_step("clock estimate NYC link"
    "${CC}" -pthread "${_clock_nyc_obj}" -o "${_clock_nyc}" -lm)

  foreach(_compiler IN ITEMS cc nyc)
    if(_compiler STREQUAL "cc")
      set(_clock_exe "${_clock_cc}")
    else()
      set(_clock_exe "${_clock_nyc}")
    endif()
    execute_process(COMMAND "${CMAKE_COMMAND}" -E env
        CLOCK_ITERS_M=40 REPS=3 "${_clock_exe}"
      RESULT_VARIABLE _clock_result OUTPUT_VARIABLE _clock_output
      ERROR_VARIABLE _clock_error TIMEOUT 20)
    if(NOT "${_clock_result}" STREQUAL "0")
      message(FATAL_ERROR "${_compiler} clock estimate failed (${_clock_result})\n${_clock_error}")
    endif()
    string(REGEX MATCH "[0-9]+\\.[0-9]+" _${_compiler}_ghz "${_clock_output}")
    if(NOT _${_compiler}_ghz)
      message(FATAL_ERROR "Could not parse ${_compiler} clock estimate: ${_clock_output}")
    endif()
  endforeach()

  foreach(_probe IN LISTS _probes)
    foreach(_compiler IN ITEMS cc nyc)
      set(_executable "${BINARY_DIR}/${_probe}-${_compiler}")
      set(_ghz "${_${_compiler}_ghz}")
      run_step("${_probe} ${_compiler} quick run"
        "${CMAKE_COMMAND}" -E env "CLOCK_GHZ=${_ghz}" QUICK=1 REPS=10
          RUNS=10 SETTLE_MS=20 "${_executable}")
    endforeach()
  endforeach()
endif()

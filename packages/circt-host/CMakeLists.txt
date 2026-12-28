cmake_minimum_required(VERSION 3.20)
project(circt-host VERSION 0.1.0 HOMEPAGE_URL "https://github.com/skryl/rhdl" LANGUAGES CXX)
include(CTest)

# The binary release bundles the C headers and shared libraries we need.
# Resolve them relative to the verified tool, never a system LLVM installation.
set(CIRCT_ROOT "" CACHE PATH "Path to the unpacked firtool-1.143.0 distribution")
if(CIRCT_ROOT)
  set(CIRCT_OPT "${CIRCT_ROOT}/bin/circt-opt")
else()
  find_program(CIRCT_OPT NAMES circt-opt REQUIRED)
  file(REAL_PATH "${CIRCT_OPT}" CIRCT_OPT)
  get_filename_component(circt_bin "${CIRCT_OPT}" DIRECTORY)
  get_filename_component(CIRCT_ROOT "${circt_bin}" DIRECTORY)
endif()

execute_process(COMMAND "${CIRCT_OPT}" --version RESULT_VARIABLE status
                OUTPUT_VARIABLE version ERROR_VARIABLE error)
if(NOT status STREQUAL "0" OR NOT version MATCHES "CIRCT[ \t]+firtool-1[.]143[.]0(-|[ \t\r\n]|$)")
  message(FATAL_ERROR "Expected circt-opt from firtool-1.143.0 at ${CIRCT_OPT}\n${version}${error}")
endif()
message(STATUS "Using CIRCT at ${CIRCT_ROOT}")

# Keep these groups aligned with the host adapter in circt-core. Import
# conversions need three extra libraries which the reader must not link.
set(headers mlir-c/IR.h mlir-c/Pass.h mlir-c/BuiltinAttributes.h
            mlir-c/BuiltinTypes.h mlir-c/Dialect/ControlFlow.h)
foreach(dialect HW Comb Arc Seq SV LLHD Moore Synth Debug Verif)
  list(APPEND headers "circt-c/Dialect/${dialect}.h")
  list(APPEND dialects "CIRCTCAPI${dialect}")
endforeach()
foreach(header IN LISTS headers)
  if(NOT EXISTS "${CIRCT_ROOT}/include/${header}")
    message(FATAL_ERROR "Missing CIRCT host header ${header}")
  endif()
endforeach()
list(APPEND dialects MLIRCAPIIR)
set(passes CIRCTCAPIConversion MLIRCAPIConversion MLIRCAPITransforms)
set(mlir_dialects MLIRCAPIArith MLIRCAPIControlFlow MLIRCAPIFunc MLIRCAPISCF)

function(add_host target)
  add_executable(${target} src/host.cpp)
  target_include_directories(${target} PRIVATE "${CIRCT_ROOT}/include")
  set_target_properties(${target} PROPERTIES
      CXX_STANDARD 17 CXX_STANDARD_REQUIRED ON CXX_EXTENSIONS OFF
      BUILD_RPATH "${CIRCT_ROOT}/lib" INSTALL_RPATH "${CIRCT_ROOT}/lib")
  foreach(name IN LISTS ARGN)
    set(library "${CIRCT_ROOT}/lib/${CMAKE_SHARED_LIBRARY_PREFIX}${name}${CMAKE_SHARED_LIBRARY_SUFFIX}")
    if(NOT EXISTS "${library}")
      message(FATAL_ERROR "Missing CIRCT host library ${library}")
    endif()
    target_link_libraries(${target} PRIVATE "${library}")
  endforeach()
endfunction()

add_host(circt-host ${dialects} ${mlir_dialects})
add_host(circt-host-import ${dialects} ${passes} ${mlir_dialects})
target_compile_definitions(circt-host-import PRIVATE RHDL_IMPORT_PASSES)
install(TARGETS circt-host circt-host-import RUNTIME DESTINATION bin)

if(BUILD_TESTING)
  find_package(Python3 REQUIRED COMPONENTS Interpreter)
  add_test(NAME host-smoke COMMAND "${Python3_EXECUTABLE}" "${CMAKE_CURRENT_SOURCE_DIR}/test/smoke.py"
           "${CIRCT_OPT}" "$<TARGET_FILE:circt-host>" "$<TARGET_FILE:circt-host-import>")
endif()

if(USE_XCF)
  add_subdirectory(libxcf)
endif()

add_library(whereami STATIC "${CMAKE_CURRENT_SOURCE_DIR}/whereami/src/whereami.c")
target_include_directories(whereami PUBLIC "${CMAKE_CURRENT_SOURCE_DIR}/whereami/src/")

set(OPENCL_PATH "${CMAKE_CURRENT_SOURCE_DIR}/OpenCL")

if(NOT(EXISTS "${OPENCL_PATH}" AND IS_DIRECTORY "${OPENCL_PATH}" AND EXISTS "${OPENCL_PATH}/CL/opencl.h"))
  message("OpenCL submodule not found. You probably want to run:\n$ git submodule init\nand then\n$ git submodule update\nOr let the OS headers to be used.")
endif()

################################################################################
# RawSpeed block

string(TOUPPER "${CMAKE_BUILD_TYPE}" CMAKE_BUILD_TYPE_UPPERCASE)

set(RAWSPEED_${CMAKE_BUILD_TYPE_UPPERCASE}_BUILD 1)
if(RAWSPEED_RELWITHDEBINFO_BUILD)
  set(CMAKE_BUILD_TYPE "Release")
endif()

SET(COMPILER_SUPPORTS_DEBUG_INFO_COMPRESSION OFF)
SET(COMPILER_SUPPORTS_DEBUG_INFO_COMPRESSION_LINK OFF)
SET(COMPILER_SUPPORTS_SPLIT_DEBUG_INFO OFF)
SET(LINKER_SUPPORTS_GDB_INDEX OFF)

set(BUILD_TESTING_SAVE "${BUILD_TESTING}")
set(BUILD_BENCHMARKING_SAVE "${BUILD_BENCHMARKING}")

set(BUILD_TESTING OFF CACHE BOOL "" FORCE)
set(BUILD_BENCHMARKING OFF CACHE BOOL "" FORCE)
set(BUILD_FUZZERS OFF CACHE BOOL "" FORCE)
set(WITH_OPENMP ${USE_OPENMP} CACHE BOOL "" FORCE)

set(RAWSPEED_PATH "${CMAKE_CURRENT_SOURCE_DIR}/rawspeed")
set(RAWSPEED_BINARY_PREFIX "darktable")

if(NOT(EXISTS "${RAWSPEED_PATH}" AND IS_DIRECTORY "${RAWSPEED_PATH}" AND EXISTS "${RAWSPEED_PATH}/CMakeLists.txt"))
  message(FATAL_ERROR "RawSpeed submodule not found. You probably want to run:\n$ git submodule init\nand then\n$ git submodule update")
endif()

set(CMAKE_INSTALL_DATAROOTDIR_SAVE "${CMAKE_INSTALL_DATAROOTDIR}")

set(CMAKE_C_FLAGS_SAVE "${CMAKE_C_FLAGS}")
set(CMAKE_CXX_FLAGS_SAVE "${CMAKE_CXX_FLAGS}")

set(CMAKE_INSTALL_DATAROOTDIR "${CMAKE_INSTALL_DATAROOTDIR}/darktable")

set(CMAKE_C_FLAGS "${CMAKE_C_FLAGS} -w")
set(CMAKE_CXX_FLAGS "${CMAKE_CXX_FLAGS} -w")

set(CMAKE_CXX_CLANG_TIDY_SAVE "${CMAKE_CXX_CLANG_TIDY}")
set(CMAKE_CXX_INCLUDE_WHAT_YOU_USE_SAVE "${CMAKE_CXX_INCLUDE_WHAT_YOU_USE}")

unset(CMAKE_CXX_CLANG_TIDY)
unset(CMAKE_CXX_INCLUDE_WHAT_YOU_USE)

# rawspeed cannot read JPEG XL yet, which Apple ProRAW uses. patch a copy in the
# build tree: the submodule stays clean, and CMake 4 refuses to write there.
# only the Apple app needs it: other builds take the submodule as it is
set(RAWSPEED_SOURCE "${RAWSPEED_PATH}")
if(APPLE)
set(RAWSPEED_PATCH "${CMAKE_SOURCE_DIR}/apple/patches/rawspeed-jpegxl.patch")
set(RAWSPEED_PATCHED "${CMAKE_BINARY_DIR}/rawspeed-patched")
find_program(PATCH_EXECUTABLE patch REQUIRED)
execute_process(COMMAND git rev-parse HEAD --absolute-git-dir
  WORKING_DIRECTORY "${RAWSPEED_PATH}"
  OUTPUT_VARIABLE RAWSPEED_REVISION OUTPUT_STRIP_TRAILING_WHITESPACE
  RESULT_VARIABLE RAWSPEED_GIT_FAILED ERROR_QUIET)
# a submodule update or a new patch makes a new copy
set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${RAWSPEED_PATCH}")
if(RAWSPEED_GIT_FAILED)
  # a source archive: its rawspeed stays the same
  set(RAWSPEED_REVISION "")
else()
  string(REGEX REPLACE "^.*\n" "" RAWSPEED_GIT_DIR "${RAWSPEED_REVISION}")
  set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${RAWSPEED_GIT_DIR}/HEAD")
endif()
file(SHA256 "${RAWSPEED_PATCH}" RAWSPEED_STAMP)
string(APPEND RAWSPEED_STAMP " ${RAWSPEED_REVISION}")
set(RAWSPEED_STAMP_OLD "")
if(EXISTS "${RAWSPEED_PATCHED}/.stamp")
  file(READ "${RAWSPEED_PATCHED}/.stamp" RAWSPEED_STAMP_OLD)
endif()
if(NOT RAWSPEED_STAMP STREQUAL RAWSPEED_STAMP_OLD)
  file(REMOVE_RECURSE "${RAWSPEED_PATCHED}")
  file(COPY "${RAWSPEED_PATH}/" DESTINATION "${RAWSPEED_PATCHED}" PATTERN ".git" EXCLUDE)
  execute_process(COMMAND "${PATCH_EXECUTABLE}" -p1 -s -i "${RAWSPEED_PATCH}"
    WORKING_DIRECTORY "${RAWSPEED_PATCHED}"
    COMMAND_ERROR_IS_FATAL ANY)
  file(WRITE "${RAWSPEED_PATCHED}/.stamp" "${RAWSPEED_STAMP}")
endif()
set(RAWSPEED_SOURCE "${RAWSPEED_PATCHED}")
endif()

add_subdirectory("${RAWSPEED_SOURCE}" ${DARKTABLE_LIBDIR}/rawspeed)
# Copying rawspeed resources to where dt expects them
add_custom_target("deploy" ALL)
SET(RAWSPEED_DATADIR "${CMAKE_CURRENT_SOURCE_DIR}/rawspeed/data")
add_custom_command(TARGET "deploy" PRE_BUILD
  COMMAND ${CMAKE_COMMAND} -E make_directory ${DARKTABLE_DATADIR}/rawspeed/
  COMMAND ${CMAKE_COMMAND} -E copy ${RAWSPEED_DATADIR}/cameras.xml ${RAWSPEED_DATADIR}/showcameras.xsl ${DARKTABLE_DATADIR}/rawspeed/
)

set(CMAKE_INSTALL_DATAROOTDIR "${CMAKE_INSTALL_DATAROOTDIR_SAVE}")

set(CMAKE_C_FLAGS "${CMAKE_C_FLAGS_SAVE}")
set(CMAKE_CXX_FLAGS "${CMAKE_CXX_FLAGS_SAVE}")

set(CMAKE_CXX_CLANG_TIDY "${CMAKE_CXX_CLANG_TIDY_SAVE}")
set(CMAKE_CXX_INCLUDE_WHAT_YOU_USE "${CMAKE_CXX_INCLUDE_WHAT_YOU_USE_SAVE}")

set(BUILD_TESTING "${BUILD_TESTING_SAVE}" CACHE BOOL "" FORCE)
set(BUILD_BENCHMARKING "${BUILD_BENCHMARKING_SAVE}" CACHE BOOL "" FORCE)

###############################################################################
# lua-scripts section

if(USE_LUA)
#
# lua system scripts
#
FILE(COPY lua-scripts DESTINATION "${DARKTABLE_DATADIR}")
install(DIRECTORY "lua-scripts" DESTINATION ${CMAKE_INSTALL_DATAROOTDIR}/darktable COMPONENT DTApplication
  PATTERN "lua-scripts/.git/*" EXCLUDE
  PATTERN "lua-scripts/.git" EXCLUDE
  PATTERN "lua-scripts/.gitignore" EXCLUDE
)
endif(USE_LUA)

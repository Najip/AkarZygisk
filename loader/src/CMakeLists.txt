cmake_minimum_required(VERSION 3.22.1)
project("loader")

# TEST BRANCH ONLY, do not merge. Release and debug loaders differ in two ways: logging (NDEBUG)
# and compiler flags. Swap the logging half so each can be tested on its own:
#   the "release" zip carries variant A: release flags, logging on
#   the "debug" zip carries variant B:   debug flags, logging off
# add_compile_options lands after the build type's own -DNDEBUG on the command line, so -U wins.
if (CMAKE_BUILD_TYPE STREQUAL "Debug")
    add_compile_options(-DNDEBUG)
else()
    add_compile_options(-UNDEBUG)
endif()

find_package(cxx REQUIRED CONFIG)

add_definitions(-DZKSU_VERSION=\"${ZKSU_VERSION}\")

aux_source_directory(common COMMON_SRC_LIST)
add_library(common STATIC ${COMMON_SRC_LIST})
target_include_directories(common PRIVATE include)
target_link_libraries(common cxx::cxx log)

aux_source_directory(injector INJECTOR_SRC_LIST)
add_library(zygisk SHARED ${INJECTOR_SRC_LIST})
target_include_directories(zygisk PRIVATE include)
target_link_libraries(zygisk cxx::cxx log common lsplt_static phmap csoloader)

aux_source_directory(ptracer PTRACER_SRC_LIST)
add_executable(libzygisk_ptrace.so ${PTRACER_SRC_LIST})
target_include_directories(libzygisk_ptrace.so PRIVATE include)
target_link_libraries(libzygisk_ptrace.so cxx::cxx log common remoteloader)

add_subdirectory(external)

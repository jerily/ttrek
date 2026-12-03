# SPDX-License-Identifier: BSD-3-Clause
# Compile the pinned release sources against the same libraries as the CLI.
foreach(package IN ITEMS tarchive tgit2)
    set(source "${CMAKE_CURRENT_SOURCE_DIR}/vendor/${package}/src/${package}.c")
    if(NOT EXISTS "${source}")
        message(FATAL_ERROR "Missing ${source}. Use the complete source archive or run git submodule update --init.")
    endif()
endforeach()
set(tjson_source "${CMAKE_CURRENT_SOURCE_DIR}/vendor/tjson/src")
set(trequests_source "${CMAKE_CURRENT_SOURCE_DIR}/vendor/trequests/src")
foreach(dir IN ITEMS "${tjson_source}" "${trequests_source}")
    if(NOT EXISTS "${dir}/library.c")
        message(FATAL_ERROR "Missing ${dir}. Use the complete source archive or run git submodule update --init.")
    endif()
endforeach()

find_program(TTREK_PATCH NAMES patch REQUIRED)

# Each configure starts from the pinned sources. Patches only touch the build tree.
function(ttrek_patch_extension package source output_dir)
    set(stage "${CMAKE_CURRENT_BINARY_DIR}/${package}")
    set(patch_file "${CMAKE_CURRENT_SOURCE_DIR}/cmake/patches/${package}.patch")
    foreach(file IN LISTS ARGN)
        configure_file("${source}/${file}" "${stage}/src/${file}" COPYONLY)
    endforeach()
    set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${patch_file}")
    execute_process(COMMAND "${TTREK_PATCH}" -f -F 0 -p1 -i "${patch_file}"
        WORKING_DIRECTORY "${stage}" COMMAND_ERROR_IS_FATAL ANY)
    set(${output_dir} "${stage}/src" PARENT_SCOPE)
endfunction()

add_library(ttrek_thashlib STATIC vendor/thashlib/src/library.c)
target_include_directories(ttrek_thashlib PRIVATE "${TCL_INCLUDE_PATH}")
target_compile_definitions(ttrek_thashlib PRIVATE STATIC_BUILD BUILD_thashlib THASHLIB_VERSION="0.1.2")
target_link_libraries(ttrek_thashlib PRIVATE ttrek_dependencies)

add_library(ttrek_tarchive STATIC vendor/tarchive/src/tarchive.c)
target_include_directories(ttrek_tarchive PRIVATE "${TCL_INCLUDE_PATH}")
target_compile_definitions(ttrek_tarchive PRIVATE STATIC_BUILD PACKAGE_VERSION="0.1.0")
target_link_libraries(ttrek_tarchive PRIVATE ttrek_libarchive)

add_library(ttrek_tgit2 STATIC vendor/tgit2/src/tgit2.c vendor/tgit2/src/workspace.c)
target_include_directories(ttrek_tgit2 PRIVATE "${TCL_INCLUDE_PATH}")
target_compile_definitions(ttrek_tgit2 PRIVATE STATIC_BUILD PACKAGE_VERSION="0.3.0")
target_link_libraries(ttrek_tgit2 PRIVATE ttrek_libgit2)

ttrek_patch_extension(tjson-1.0.30 "${tjson_source}" tjson_patched cJSON/cJSON.c cJSON/cJSON.h)
add_library(ttrek_tjson STATIC
    "${tjson_source}/library.c"
    "${tjson_patched}/cJSON/cJSON.c"
    "${tjson_source}/jsonpath/jsonpath.c"
    "${tjson_source}/custom_triple_notation/custom_triple_notation.c")
target_include_directories(ttrek_tjson PRIVATE "${TCL_INCLUDE_PATH}")
target_compile_definitions(ttrek_tjson PRIVATE STATIC_BUILD BUILD_tjson VERSION=1.0.30)

file(GLOB trequests_files RELATIVE "${trequests_source}" CONFIGURE_DEPENDS
    "${trequests_source}/*.c" "${trequests_source}/*.h")
ttrek_patch_extension(trequests-1.3.0 "${trequests_source}" trequests_source ${trequests_files})
add_library(ttrek_trequests STATIC
    "${trequests_source}/library.c" "${trequests_source}/common.c"
    "${trequests_source}/treqSession.c" "${trequests_source}/treqRequest.c"
    "${trequests_source}/treqRequestAuth.c" "${trequests_source}/treqPool.c")
target_include_directories(ttrek_trequests PRIVATE "${TCL_INCLUDE_PATH}")
target_compile_definitions(ttrek_trequests PRIVATE STATIC_BUILD VERSION=1.3.0)
target_link_libraries(ttrek_trequests PRIVATE ttrek_dependencies)

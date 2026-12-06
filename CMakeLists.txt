cmake_minimum_required(VERSION 3.22.1)
project(ttrek VERSION 2.1.0 LANGUAGES C CXX)

option(USE_SYSTEM_LIBS "Link against system development libraries" OFF)
option(USE_CPPCHECK "Enable source testing with cppcheck at build time" OFF)

if (NOT CMAKE_BUILD_TYPE OR CMAKE_BUILD_TYPE STREQUAL "")
    set(CMAKE_BUILD_TYPE "Release" CACHE STRING "" FORCE)
endif()

message(STATUS "Build type: ${CMAKE_BUILD_TYPE}")

set(TARGET ${PROJECT_NAME})
set(CMAKE_C_STANDARD   11)
set(CMAKE_C_STANDARD_REQUIRED true)
set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED true)
set(THREADS_PREFER_PTHREAD_FLAG ON)

list(APPEND CMAKE_MODULE_PATH "${CMAKE_CURRENT_SOURCE_DIR}/cmake")

if (NOT APPLE)
    set(EXTRA_LIBS "-lm")
else()
    find_library(CORE_FOUNDATION CoreFoundation)
    message(STATUS "CORE_FOUNDATION: ${CORE_FOUNDATION}")
    set(EXTRA_LIBS "-framework CoreFoundation -framework SystemConfiguration")
endif()

#set(CMAKE_VERBOSE_MAKEFILE ON)

add_compile_options(-Wall -Wextra -Wpedantic)
add_compile_definitions(TCL_THREADS PROJECT_VERSION=${PROJECT_VERSION})

if ("${CMAKE_BUILD_TYPE}" STREQUAL "Debug")
    add_compile_options(-fPIE -g -fsanitize=undefined -fsanitize=address)
    add_link_options(-fsanitize=undefined -fsanitize=address)
    set(CMAKE_C_FLAGS "-DDEBUG ${CMAKE_C_FLAGS}")
else()
    add_compile_definitions(NDEBUG)
endif ()

if(USE_CPPCHECK)
    find_program(cppcheck NAMES cppcheck)
    message(STATUS "cppcheck: ${cppcheck}")
    if(NOT (cppcheck MATCHES "NOTFOUND"))

        set (CPPCHECK_COMMON_OPTIONS
            --quiet
            --enable=all
            --inconclusive
            --inline-suppr
            --error-exitcode=0
            --suppress=missingIncludeSystem
            --suppress=constParameterPointer
            --suppress=constVariablePointer
            --suppress=unusedFunction
            --suppress=unmatchedSuppression
            --suppress=checkersReport
            -I"${CMAKE_INSTALL_PREFIX}/include")

        set (CMAKE_CXX_CPPCHECK "${cppcheck}" --language=c++ "${CPPCHECK_COMMON_OPTIONS}")
        set (CMAKE_C_CPPCHECK "${cppcheck}" --language=c "${CPPCHECK_COMMON_OPTIONS}")

    endif()
else()
    message(STATUS "cppcheck: is not enabled")
endif()

file(GLOB help_resources CONFIGURE_DEPENDS "${CMAKE_CURRENT_SOURCE_DIR}/docs/help_*.txt")
set(shell_resources src/activate.sh src/activate.zsh src/script_package.sh src/script_header.sh src/install_common_static.sh
    src/install_common_dynamic.sh src/check_dependencies.sh)

add_executable(${TARGET}
    src/activateShell.c src/common.c src/launcher.c src/tclRelease.cc)

add_library(ttrek_dependencies INTERFACE)
add_library(ttrek_libgit2 INTERFACE)
add_library(ttrek_libarchive INTERFACE)
find_package(Threads REQUIRED)
if(USE_SYSTEM_LIBS)
    find_package(OpenSSL 3.0 REQUIRED)
    find_package(CURL REQUIRED)
    find_package(ZLIB REQUIRED)
    find_package(LibArchive 3.3 REQUIRED)
    find_package(PkgConfig REQUIRED)
    pkg_check_modules(GIT2 REQUIRED IMPORTED_TARGET libgit2>=1.9)
    pkg_search_module(TCL REQUIRED IMPORTED_TARGET tcl9.0 tcl>=9.0)
    if(NOT TCL_VERSION MATCHES "^9[.]0([.]|$)")
        message(FATAL_ERROR "The system build requires Tcl 9.0.x, found ${TCL_VERSION}")
    endif()
    find_path(TTREK_TCL90_INCLUDE_DIR tcl.h HINTS ${TCL_INCLUDE_DIRS} REQUIRED)
    set(TCL_INCLUDE_PATH "${TTREK_TCL90_INCLUDE_DIR}")
    find_library(TTREK_TCL90_STUB_LIBRARY NAMES tclstub9.0 tclstub NAMES_PER_DIR HINTS ${TCL_LIBRARY_DIRS} REQUIRED)
    target_link_libraries(ttrek_libgit2 INTERFACE PkgConfig::GIT2)
    target_link_libraries(ttrek_libarchive INTERFACE LibArchive::LibArchive)
    target_link_libraries(ttrek_dependencies INTERFACE PkgConfig::TCL
        CURL::libcurl OpenSSL::SSL OpenSSL::Crypto ZLIB::ZLIB)
else()
    set(static_libdir "${CMAKE_INSTALL_PREFIX}/lib")
    set(TCL_INCLUDE_PATH "${CMAKE_INSTALL_PREFIX}/include")
    find_library(TTREK_TCL90_STUB_LIBRARY NAMES libtclstub.a libtclstub9.0.a PATHS "${static_libdir}" NO_DEFAULT_PATH REQUIRED)
    find_library(TTREK_TCL90_LIBRARY NAMES libtcl9.0.a PATHS "${static_libdir}" NO_DEFAULT_PATH REQUIRED)
    find_library(TTREK_GIT2_LIBRARY NAMES libgit2.a PATHS "${static_libdir}" NO_DEFAULT_PATH REQUIRED)
    find_library(TTREK_ARCHIVE_LIBRARY NAMES libarchive.a PATHS "${static_libdir}" NO_DEFAULT_PATH REQUIRED)
    find_library(TTREK_CURL_LIBRARY NAMES libcurl.a PATHS "${static_libdir}" NO_DEFAULT_PATH REQUIRED)
    find_library(TTREK_SSL_LIBRARY NAMES libssl.a PATHS "${static_libdir}" "${CMAKE_INSTALL_PREFIX}/lib64" NO_DEFAULT_PATH REQUIRED)
    find_library(TTREK_CRYPTO_LIBRARY NAMES libcrypto.a PATHS "${static_libdir}" "${CMAKE_INSTALL_PREFIX}/lib64" NO_DEFAULT_PATH REQUIRED)
    find_library(TTREK_ZLIB_LIBRARY NAMES libz.a PATHS "${static_libdir}" NO_DEFAULT_PATH REQUIRED)
    target_include_directories(ttrek_dependencies INTERFACE "${CMAKE_INSTALL_PREFIX}/include")
    target_include_directories(ttrek_libgit2 INTERFACE "${CMAKE_INSTALL_PREFIX}/include")
    target_include_directories(ttrek_libarchive INTERFACE "${CMAKE_INSTALL_PREFIX}/include")
    target_link_libraries(ttrek_libarchive INTERFACE ${TTREK_ARCHIVE_LIBRARY}
        ${TTREK_CRYPTO_LIBRARY} ${TTREK_ZLIB_LIBRARY})
    target_link_libraries(ttrek_libgit2 INTERFACE ${TTREK_GIT2_LIBRARY} ${TTREK_SSL_LIBRARY}
        ${TTREK_CRYPTO_LIBRARY} ${TTREK_ZLIB_LIBRARY} ${CMAKE_DL_LIBS})
    target_link_libraries(ttrek_dependencies INTERFACE ${TTREK_TCL90_LIBRARY}
        ${TTREK_CURL_LIBRARY} ${TTREK_SSL_LIBRARY}
        ${TTREK_CRYPTO_LIBRARY} ${TTREK_ZLIB_LIBRARY})
endif()
target_link_libraries(ttrek_dependencies INTERFACE Threads::Threads ${EXTRA_LIBS} ${CMAKE_DL_LIBS})
target_include_directories(${TARGET} PRIVATE "${CMAKE_CURRENT_BINARY_DIR}")
target_link_libraries(${TARGET} PRIVATE ttrek_dependencies)
if (NOT APPLE AND NOT USE_SYSTEM_LIBS)
    if(${CMAKE_BUILD_TYPE} MATCHES "Release*")
        include(CheckSymbolExists)
        check_symbol_exists(__GLIBC__ "features.h" TTREK_USE_GLIBC)
        if(TTREK_USE_GLIBC)
            # Static glibc can dlopen incompatible host NSS modules during DNS
            # lookups. Use the host libc while keeping other dependencies static.
            # The compatibility binary must use the same C++ runtime as production.
            target_link_options(ttrek_dependencies INTERFACE -static-libgcc -static-libstdc++)
        else()
            target_link_options(ttrek_dependencies INTERFACE -static)
        endif()
    endif()
endif()

include(CTest)
set(TCL_STUB_LIBRARY "${TTREK_TCL90_STUB_LIBRARY}")
find_program(TTREK_TCL90_TCLSH NAMES tclsh9.0 HINTS "${CMAKE_INSTALL_PREFIX}/bin" REQUIRED)
set(TCL_TCLSH "${TTREK_TCL90_TCLSH}")
set(tcl_header "${TCL_INCLUDE_PATH}/tcl.h")
set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${tcl_header}")
file(STRINGS "${tcl_header}" tcl_patch_line REGEX "define[ \t]+TCL_PATCH_LEVEL[ \t]+")
if(NOT tcl_patch_line MATCHES [=["(9[.]0[.][0-9]+)"]=])
    message(FATAL_ERROR "Expected Tcl 9.0.x headers in ${TCL_INCLUDE_PATH}")
endif()
set(ttrek_tcl_patch_level "${CMAKE_MATCH_1}")
add_subdirectory(vendor/satdepsolver-cpp EXCLUDE_FROM_ALL)
add_subdirectory(vendor/satdepsolver-tcl EXCLUDE_FROM_ALL)

include(cmake/EmbeddedPackages.cmake)

file(GLOB TTREK_TCL_MODULES CONFIGURE_DEPENDS "${CMAKE_CURRENT_SOURCE_DIR}/tcl/*.tcl")
set(runtime_archive "${CMAKE_CURRENT_BINARY_DIR}/runtime_archive.c")
add_custom_command(OUTPUT "${runtime_archive}"
    COMMAND "${TCL_TCLSH}" "${CMAKE_CURRENT_SOURCE_DIR}/cmake/BundleRuntime.tcl"
        "${CMAKE_CURRENT_SOURCE_DIR}/tcl" "${runtime_archive}" "${ttrek_tcl_patch_level}"
    DEPENDS "${tcl_header}" "${CMAKE_CURRENT_SOURCE_DIR}/cmake/BundleRuntime.tcl" "${TCL_TCLSH}" ${TTREK_TCL_MODULES} ${help_resources} ${shell_resources}
        vendor/thashlib/LICENSE vendor/tarchive/LICENSE vendor/tgit2/LICENSE vendor/tjson/LICENSE vendor/trequests/LICENSE
        LICENSE vendor/satdepsolver-tcl/LICENSE vendor/satdepsolver-tcl/licenses/ttrek-MIT.txt
        vendor/satdepsolver-tcl/licenses/semver-MIT.txt vendor/satdepsolver-tcl/licenses/Range-MPL-2.0.txt
        vendor/satdepsolver-tcl/licenses/satdepsolver-BSD-3-Clause.txt vendor/tjson/src/cJSON/cJSON.h
    VERBATIM)
add_library(ttrek_runtime_archive OBJECT "${runtime_archive}")

function(ttrek_enable_tcl target)
    target_sources(${target} PRIVATE src/tclRuntime.cc src/tclProcess.cc src/tclSources.cc)
    target_link_libraries(${target} PRIVATE ttrek_runtime_archive satdepsolver-tcl::static
        ttrek_thashlib ttrek_tarchive ttrek_tgit2 ttrek_tjson ttrek_trequests ttrek_dependencies)
endfunction()

get_target_property(TTREK_COMMON_SOURCES ttrek SOURCES)
ttrek_enable_tcl(ttrek)
install(TARGETS ${TARGET} RUNTIME DESTINATION bin)

if(BUILD_TESTING)
    # The binding registers these tests itself only in standalone builds.
    add_custom_target(solver_binding_test_module ALL DEPENDS satdepsolver_tcl_shared)
    add_test(NAME solver_binding COMMAND "${TCL_TCLSH}" "${CMAKE_CURRENT_SOURCE_DIR}/tests/solver_binding.tcl"
        "$<TARGET_FILE:satdepsolver_tcl_shared>" "${CMAKE_CURRENT_SOURCE_DIR}/vendor/satdepsolver-tcl/tests/binding.tcl")
    add_test(NAME semver COMMAND "${TCL_TCLSH}" "${CMAKE_CURRENT_SOURCE_DIR}/vendor/satdepsolver-tcl/tests/semver.tcl"
        "$<TARGET_FILE:satdepsolver_tcl_shared>")
    find_package(Python3 COMPONENTS Interpreter REQUIRED)
    add_test(NAME package_solver COMMAND ${Python3_EXECUTABLE} ${CMAKE_CURRENT_SOURCE_DIR}/tests/package_solver.py
        $<TARGET_FILE:ttrek> "${CMAKE_CURRENT_SOURCE_DIR}/src/sat-solver/tests/fixtures/registry.json")
    add_test(NAME standalone COMMAND ${Python3_EXECUTABLE} ${CMAKE_CURRENT_SOURCE_DIR}/tests/standalone.py
        $<TARGET_FILE:ttrek>)
    add_test(NAME cmake_logging COMMAND ${Python3_EXECUTABLE} ${CMAKE_CURRENT_SOURCE_DIR}/tests/cmake_logging.py)
    add_test(NAME release_abi COMMAND ${Python3_EXECUTABLE} ${CMAKE_CURRENT_SOURCE_DIR}/tests/release_abi.py)
    add_test(NAME help COMMAND ${Python3_EXECUTABLE} ${CMAKE_CURRENT_SOURCE_DIR}/tests/help.py
        $<TARGET_FILE:ttrek>)
    add_test(NAME use_flags COMMAND ${Python3_EXECUTABLE} ${CMAKE_CURRENT_SOURCE_DIR}/tests/use_flags.py
        $<TARGET_FILE:ttrek>)
    add_test(NAME project_scripts COMMAND ${Python3_EXECUTABLE} ${CMAKE_CURRENT_SOURCE_DIR}/tests/project_scripts.py
        $<TARGET_FILE:ttrek>)
    add_test(NAME activate COMMAND ${Python3_EXECUTABLE} ${CMAKE_CURRENT_SOURCE_DIR}/tests/activate.py
        $<TARGET_FILE:ttrek>)
    set_tests_properties(activate PROPERTIES TIMEOUT 60)
    find_program(TTREK_TEST_ZSH NAMES zsh)
    if(TTREK_TEST_ZSH)
        add_test(NAME activate_zsh COMMAND ${Python3_EXECUTABLE} ${CMAKE_CURRENT_SOURCE_DIR}/tests/activate.py
            $<TARGET_FILE:ttrek> "${TTREK_TEST_ZSH}")
        set_tests_properties(activate_zsh PROPERTIES TIMEOUT 60)
    endif()
    add_test(NAME unpack COMMAND ${Python3_EXECUTABLE} ${CMAKE_CURRENT_SOURCE_DIR}/tests/unpack.py
        $<TARGET_FILE:ttrek>)
    # The dependency build installs curl here. Prefer it over a host curl that
    # may be sandboxed and unable to read the tests' temporary file:// archives.
    find_program(TTREK_TEST_CURL NAMES curl HINTS "${CMAKE_INSTALL_PREFIX}/bin" REQUIRED)
    set(TTREK_V1_EXECUTABLE "$ENV{TTREK_V1_EXECUTABLE}" CACHE FILEPATH
        "Released ttrek 1.9.0 executable for the state compatibility test")
    if(TTREK_V1_EXECUTABLE)
        if(NOT EXISTS "${TTREK_V1_EXECUTABLE}")
            message(FATAL_ERROR "Missing ttrek reference executable: ${TTREK_V1_EXECUTABLE}")
        endif()
        add_test(NAME v2_state_interop COMMAND ${Python3_EXECUTABLE} ${CMAKE_CURRENT_SOURCE_DIR}/tests/v2_state_interop.py
            "${TTREK_V1_EXECUTABLE}" $<TARGET_FILE:ttrek>)
    else()
        message(STATUS "Set TTREK_V1_EXECUTABLE to enable v1 state compatibility testing")
    endif()
    add_executable(ttrek_fixture ${TTREK_COMMON_SOURCES})
    # Debug diagnostics must also leave generated stdout scripts intact.
    target_compile_definitions(ttrek_fixture PRIVATE DEBUG)
    target_compile_definitions(ttrek_fixture PRIVATE TTREK_TEST_RELEASES)
    target_include_directories(ttrek_fixture PRIVATE src "${CMAKE_CURRENT_BINARY_DIR}")
    ttrek_enable_tcl(ttrek_fixture)
    add_test(NAME version COMMAND ${Python3_EXECUTABLE} ${CMAKE_CURRENT_SOURCE_DIR}/tests/version.py
        $<TARGET_FILE:ttrek> $<TARGET_FILE:ttrek_fixture> $<CONFIG>)
    add_test(NAME telemetry COMMAND ${Python3_EXECUTABLE} ${CMAKE_CURRENT_SOURCE_DIR}/tests/telemetry.py
        $<TARGET_FILE:ttrek> ${CMAKE_COMMAND} "${TTREK_TEST_CURL}")
    if(CMAKE_SYSTEM_NAME STREQUAL "Linux")
        find_program(TTREK_TEST_OPENSSL NAMES openssl HINTS "${CMAKE_INSTALL_PREFIX}/bin" REQUIRED)
        add_test(NAME https COMMAND ${Python3_EXECUTABLE} ${CMAKE_CURRENT_SOURCE_DIR}/tests/https.py
            $<TARGET_FILE:ttrek> "${TTREK_TEST_OPENSSL}" $<TARGET_FILE:ttrek_fixture>)
    endif()
    add_test(NAME languages COMMAND ${Python3_EXECUTABLE} ${CMAKE_CURRENT_SOURCE_DIR}/tests/languages.py
        $<TARGET_FILE:ttrek>)
    add_test(NAME search_http COMMAND ${Python3_EXECUTABLE} ${CMAKE_CURRENT_SOURCE_DIR}/tests/search_http.py
        $<TARGET_FILE:ttrek>)
    add_test(NAME clone COMMAND ${Python3_EXECUTABLE} ${CMAKE_CURRENT_SOURCE_DIR}/tests/clone.py
        $<TARGET_FILE:ttrek_fixture>)
    add_test(NAME gen_script COMMAND ${Python3_EXECUTABLE} ${CMAKE_CURRENT_SOURCE_DIR}/tests/gen_script.py
        $<TARGET_FILE:ttrek_fixture> ${CMAKE_COMMAND} "${TTREK_TEST_CURL}")
    add_test(NAME local_registry COMMAND ${Python3_EXECUTABLE} ${CMAKE_CURRENT_SOURCE_DIR}/tests/local_registry.py
        $<TARGET_FILE:ttrek> ${CMAKE_COMMAND} "${TTREK_TEST_CURL}")
    add_test(NAME download_fallback COMMAND ${Python3_EXECUTABLE} ${CMAKE_CURRENT_SOURCE_DIR}/tests/download_fallback.py
        $<TARGET_FILE:ttrek_fixture>)
    add_test(NAME download COMMAND ${Python3_EXECUTABLE} ${CMAKE_CURRENT_SOURCE_DIR}/tests/download.py
        $<TARGET_FILE:ttrek> ${CMAKE_COMMAND} "${TTREK_TEST_CURL}")
    add_test(NAME shared_sources COMMAND ${Python3_EXECUTABLE} ${CMAKE_CURRENT_SOURCE_DIR}/tests/shared_sources.py
        $<TARGET_FILE:ttrek> ${CMAKE_COMMAND} "${TTREK_TEST_CURL}")
    add_test(NAME source_cleanup COMMAND ${Python3_EXECUTABLE} ${CMAKE_CURRENT_SOURCE_DIR}/tests/source_cleanup.py
        $<TARGET_FILE:ttrek> ${CMAKE_COMMAND} "${TTREK_TEST_CURL}")
    add_test(NAME metapackages COMMAND ${Python3_EXECUTABLE} ${CMAKE_CURRENT_SOURCE_DIR}/tests/metapackages.py
        $<TARGET_FILE:ttrek> ${CMAKE_COMMAND} "${TTREK_TEST_CURL}")
    add_test(NAME dependencies COMMAND ${Python3_EXECUTABLE} ${CMAKE_CURRENT_SOURCE_DIR}/tests/dependencies.py
        $<TARGET_FILE:ttrek>)
    add_test(NAME recipe_dependencies COMMAND ${Python3_EXECUTABLE} ${CMAKE_CURRENT_SOURCE_DIR}/tests/recipe_dependencies.py
        $<TARGET_FILE:ttrek> ${CMAKE_COMMAND} "${TTREK_TEST_CURL}")
    add_test(NAME external_dependencies COMMAND ${Python3_EXECUTABLE} ${CMAKE_CURRENT_SOURCE_DIR}/tests/external_dependencies.py
        $<TARGET_FILE:ttrek> ${CMAKE_COMMAND} "${TTREK_TEST_CURL}")
    add_test(NAME install_options COMMAND ${Python3_EXECUTABLE} ${CMAKE_CURRENT_SOURCE_DIR}/tests/install_options.py
        $<TARGET_FILE:ttrek> ${CMAKE_COMMAND} "${TTREK_TEST_CURL}")
    add_test(NAME sync_self_update COMMAND ${Python3_EXECUTABLE} ${CMAKE_CURRENT_SOURCE_DIR}/tests/sync_self_update.py
        $<TARGET_FILE:ttrek_fixture> $<TARGET_FILE:ttrek>)
    add_test(NAME registry_sources COMMAND ${Python3_EXECUTABLE} ${CMAKE_CURRENT_SOURCE_DIR}/tests/registry_sources.py
        $<TARGET_FILE:ttrek>)
endif()

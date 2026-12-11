cmake_minimum_required(VERSION 3.18)
project(crossfade_ios_core VERSION 0.1.0 LANGUAGES C CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)

if(APPLE)
    enable_language(OBJCXX)
    set(CMAKE_OBJCXX_STANDARD 17)
    set(CMAKE_OBJCXX_STANDARD_REQUIRED ON)
endif()

find_package(SQLite3 REQUIRED)
find_package(Threads REQUIRED)

set(CORE_SOURCES
    core/json_value.cpp
    core/innertube.cpp
    core/browse.cpp
    core/cache_db.cpp
    bridge/cf_bridge.cpp
)

if(APPLE)
    list(APPEND CORE_SOURCES core/http_apple.mm)
else()
    list(APPEND CORE_SOURCES core/http_httplib.cpp)
    find_package(OpenSSL QUIET)
endif()

add_library(crossfade_core STATIC ${CORE_SOURCES})

target_include_directories(crossfade_core
    PUBLIC
        ${CMAKE_CURRENT_SOURCE_DIR}/core
        ${CMAKE_CURRENT_SOURCE_DIR}/bridge
    PRIVATE
        ${CMAKE_CURRENT_SOURCE_DIR}/external
)

target_compile_options(crossfade_core PRIVATE -Wall -Wextra -Wno-unused-parameter)

if(APPLE)
    target_compile_options(crossfade_core PRIVATE $<$<COMPILE_LANGUAGE:OBJCXX>:-fobjc-arc>)
    target_link_libraries(crossfade_core PUBLIC "-framework Foundation" SQLite::SQLite3 Threads::Threads)
else()
    if(OpenSSL_FOUND)
        target_compile_definitions(crossfade_core PRIVATE P100_HAVE_OPENSSL CPPHTTPLIB_OPENSSL_SUPPORT)
        target_link_libraries(crossfade_core PUBLIC OpenSSL::SSL OpenSSL::Crypto)
    endif()
    target_link_libraries(crossfade_core PUBLIC SQLite::SQLite3 Threads::Threads)
endif()

include(CTest)
if(BUILD_TESTING)
    add_executable(test_core_bridge tests/test_core_bridge.cpp)
    target_link_libraries(test_core_bridge PRIVATE crossfade_core)
    add_test(NAME test_core_bridge COMMAND test_core_bridge)
endif()

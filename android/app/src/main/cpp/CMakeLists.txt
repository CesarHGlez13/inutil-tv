cmake_minimum_required(VERSION 3.22.1)
project(inutix_retro LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

add_library(
    inutix_retro
    SHARED
    inutix_rollback.cpp
    inutix_audio.cpp
    inutix_retro_engine.cpp
)

target_compile_options(
    inutix_retro
    PRIVATE
    -O3
    -DNDEBUG
    -fvisibility=hidden
    -Wall
    -Wextra
    -Wno-unused-parameter
)

find_library(log-lib log)
find_library(android-lib android)
find_library(opensles-lib OpenSLES)
find_library(z-lib z)

target_link_libraries(
    inutix_retro
    ${log-lib}
    ${android-lib}
    ${opensles-lib}
    ${z-lib}
    dl
)

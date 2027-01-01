cmake_minimum_required(VERSION 3.22.1)
project(inutix_retro LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

find_package(oboe REQUIRED CONFIG)

add_library(
    inutix_retro
    SHARED
    inutix_rollback.cpp
    inutix_audio.cpp
    inutix_gl_renderer.cpp
    inutix_vk_renderer.cpp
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
find_library(egl-lib EGL)
find_library(gles3-lib GLESv3)
find_library(z-lib z)

target_link_libraries(
    inutix_retro
    PRIVATE
    oboe::oboe
    ${log-lib}
    ${android-lib}
    ${egl-lib}
    ${gles3-lib}
    ${z-lib}
    dl
)

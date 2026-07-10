cmake_minimum_required(VERSION 3.22.1)
project("mp3lame-jni")

file(GLOB LAME_SOURCES ${CMAKE_CURRENT_SOURCE_DIR}/lame-src/*.c)

add_library(mp3lame STATIC ${LAME_SOURCES})
target_include_directories(mp3lame PUBLIC
    ${CMAKE_CURRENT_SOURCE_DIR}
    ${CMAKE_CURRENT_SOURCE_DIR}/lame-include
    ${CMAKE_CURRENT_SOURCE_DIR}/lame-src)
target_compile_definitions(mp3lame PRIVATE HAVE_CONFIG_H)
target_compile_options(mp3lame PRIVATE -O2 -fno-strict-aliasing
    -Wno-implicit-function-declaration -Wno-deprecated-non-prototype
    -Wno-absolute-value -Wno-error)

add_library(mp3lame-jni SHARED mp3lame_jni.cpp)
find_library(log-lib log)
target_link_libraries(mp3lame-jni mp3lame ${log-lib})

# Android 15+ requires native libraries aligned for 16KB memory pages.
target_link_options(mp3lame-jni PRIVATE "-Wl,-z,max-page-size=16384")

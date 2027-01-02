# Slice K (9.4): NDK signal-capture library (tongcut_crash.cpp).
# Own code, no third-party native deps; built for the app's
# abiFilters only (arm64-v8a shipped, x86_64 emulator CI).
cmake_minimum_required(VERSION 3.22.1)
project(tongcut_crash)

add_library(tongcut_crash SHARED tongcut_crash.cpp)
target_compile_options(tongcut_crash PRIVATE -Wall -Wextra -O2)
# 16 KB page-size alignment for newer Android devices.
target_link_options(tongcut_crash PRIVATE "-Wl,-z,max-page-size=16384")

cmake_minimum_required(VERSION 3.22.1)
project(durnengine LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

# 复用桌面端同一份 C++17 内核源码（单一实现，避免两套逻辑分叉）。
set(DURN_ENGINE_DIR ${CMAKE_CURRENT_SOURCE_DIR}/../../../../../../Sources/DurnEngineC)

add_library(durnengine SHARED
    ${DURN_ENGINE_DIR}/durn_engine.cpp
    ${DURN_ENGINE_DIR}/rime_algebra.cpp
    durn_engine_jni.cpp
)

target_include_directories(durnengine PRIVATE ${DURN_ENGINE_DIR}/include)
target_compile_options(durnengine PRIVATE -O2 -fexceptions)
find_library(log-lib log)
target_link_libraries(durnengine ${log-lib})

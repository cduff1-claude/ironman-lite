cmake_minimum_required(VERSION 3.21)
project(IronmanLite LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_MSVC_RUNTIME_LIBRARY "MultiThreaded$<$<CONFIG:Debug>:Debug>")

include(FetchContent)
FetchContent_Declare(
  RED4ext.SDK
  GIT_REPOSITORY https://github.com/WopsS/RED4ext.SDK.git
  GIT_TAG a8387fdd343564c0d5bf6fe6e0b9d9dc666ba551
)
set(RED4EXT_HEADER_ONLY ON CACHE BOOL "" FORCE)
FetchContent_MakeAvailable(RED4ext.SDK)

add_library(IronmanLite SHARED src/Main.cpp)
target_link_libraries(IronmanLite PRIVATE RED4ext::SDK bcrypt)
target_compile_definitions(IronmanLite PRIVATE WIN32_LEAN_AND_MEAN NOMINMAX UNICODE _UNICODE)

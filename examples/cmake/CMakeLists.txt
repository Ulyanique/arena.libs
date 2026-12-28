cmake_minimum_required(VERSION 3.16)
project(arena_smoke C)

set(CMAKE_C_STANDARD 99)
set(CMAKE_C_STANDARD_REQUIRED ON)
if(NOT CMAKE_BUILD_TYPE)
  set(CMAKE_BUILD_TYPE Release)
endif()

add_library(greet STATIC src/greet.c)
target_include_directories(greet PUBLIC ${CMAKE_CURRENT_SOURCE_DIR}/src)

add_executable(smoke src/main.c)
target_link_libraries(smoke PRIVATE greet)
target_compile_definitions(smoke PRIVATE CMAKE_VERSION_STRING="${CMAKE_VERSION}")

enable_testing()
add_executable(test_greet tests/test_greet.c)
target_link_libraries(test_greet PRIVATE greet)
add_test(NAME greet_returns_greeting COMMAND test_greet)

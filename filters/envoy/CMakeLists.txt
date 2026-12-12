cmake_minimum_required(VERSION 3.16)
project(envoy_zlstack_filter CXX C)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_POSITION_INDEPENDENT_CODE ON)

set(ZLSTACK_SDK_DIR "${CMAKE_CURRENT_SOURCE_DIR}/../..")
set(ZLSTACK_INCLUDE_DIR "${ZLSTACK_SDK_DIR}/include")
set(ZLSTACK_ABI_INCLUDE_DIR "${ZLSTACK_SDK_DIR}/../zlstack-abi/include")
set(ZLSTACK_LIB_DIR "${ZLSTACK_SDK_DIR}/zig-out/lib")

include_directories(
    ${CMAKE_CURRENT_SOURCE_DIR}/include
    ${ZLSTACK_INCLUDE_DIR}
    ${ZLSTACK_ABI_INCLUDE_DIR}
)

link_directories(
    ${ZLSTACK_LIB_DIR}
    ${ZLSTACK_SDK_DIR}/../zlstack/zig-out/lib
)

# 1. Envoy zlstack filter shared library
add_library(envoy_zlstack_filter SHARED
    src/zlstack_filter.cc
)

target_link_libraries(envoy_zlstack_filter PRIVATE
    zlstack_sdk
    pthread
)

set_target_properties(envoy_zlstack_filter PROPERTIES
    INSTALL_RPATH "${ZLSTACK_LIB_DIR}"
    BUILD_WITH_INSTALL_RPATH TRUE
)

# 2. Standalone unit test suite
add_executable(zlstack_filter_test
    test/zlstack_filter_test.cc
    src/zlstack_filter.cc
)

target_link_libraries(zlstack_filter_test PRIVATE
    zlstack_sdk
    pthread
)

set_target_properties(zlstack_filter_test PROPERTIES
    INSTALL_RPATH "${ZLSTACK_LIB_DIR}"
    BUILD_WITH_INSTALL_RPATH TRUE
)

enable_testing()
add_test(NAME zlstack_filter_unit_test COMMAND zlstack_filter_test)

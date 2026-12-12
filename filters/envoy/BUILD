load(
    "@envoy//bazel:envoy_build_system.bzl",
    "envoy_cc_library",
    "envoy_cc_test",
    "envoy_package",
)

envoy_package()

licenses(["notice"])  # Apache 2

envoy_cc_library(
    name = "zlstack_filter_lib",
    srcs = ["src/zlstack_filter.cc"],
    hdrs = [
        "include/zlstack_envoy_common.h",
        "include/zlstack_lease_holder.h",
        "include/zlstack_io_handle.h",
        "include/zlstack_transport_socket.h",
        "include/zlstack_filter.h",
    ],
    repository = "@envoy",
    deps = [
        "@envoy//envoy/network:filter_interface",
        "@envoy//envoy/network:transport_socket_interface",
        "@envoy//envoy/network:io_handle_interface",
        "@envoy//source/common/buffer:buffer_lib",
        "@envoy//source/common/common:minimal_logger_lib",
        "//external:zlstack_sdk_lib",
    ],
)

envoy_cc_test(
    name = "zlstack_filter_test",
    srcs = ["test/zlstack_filter_test.cc"],
    repository = "@envoy",
    deps = [
        ":zlstack_filter_lib",
        "@envoy//test/test_common:utility_lib",
    ],
)

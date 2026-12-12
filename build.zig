const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    // 引入 zlstack_abi 作为依赖（共享类型层）
    const zabi_dep = b.dependency("zlstack_abi", .{
        .target = target,
        .optimize = optimize,
    });

    const Backend = enum { posix, zlstack };
    const zlcore_dep = b.dependency("zlcore", .{
        .target = target,
        .optimize = optimize,
        .backend = @as(Backend, .zlstack),
    });

    // SDK 导入稳定 ABI 契约与 zlcore 运行时引擎。
    const lib_mod = b.createModule(.{
        .root_source_file = b.path("src/lib.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    lib_mod.addImport("zlstack_abi", zabi_dep.module("zlstack_abi"));
    lib_mod.addImport("zlcore", zlcore_dep.module("zlcore"));

    // SDK/API 版本单一真相源：由 build option 注入，client.zig 的
    // zstack_get_sdk_version / zstack_get_api_version 直接读取，消除硬编码。
    const sdk_ver_str = b.option([]const u8, "sdk-version", "SDK 版本 major.minor.patch（默认对齐 build.zig.zon）") orelse "0.2.0";
    var ver_it = std.mem.splitScalar(u8, sdk_ver_str, '.');
    const ver_major = std.fmt.parseInt(u32, ver_it.first(), 10) catch 0;
    const ver_minor = std.fmt.parseInt(u32, ver_it.next() orelse "0", 10) catch 0;
    const ver_patch = std.fmt.parseInt(u32, ver_it.next() orelse "0", 10) catch 0;
    const sdk_build_opts = b.addOptions();
    sdk_build_opts.addOption(u32, "sdk_version", ver_major * 10000 + ver_minor * 100 + ver_patch);
    sdk_build_opts.addOption(u32, "api_version", 1);
    lib_mod.addOptions("build_options", sdk_build_opts);

    // 构建动态库（Dynamic library）
    // 库名使用 zlstack_sdk 以区别于 zlstack 运行时实现库
    const lib = b.addLibrary(.{
        .name = "zlstack_sdk",
        .linkage = .dynamic,
        .root_module = lib_mod,
    });

    // 确保 C ABI 符号被导出，以便 C 语言调用者链接
    lib.bundle_compiler_rt = true;

    b.installArtifact(lib);

    // 安装 C 头文件到输出目录，方便 C 项目引用
    const header_step = b.addInstallFile(b.path("include/zlstack.h"), "include/zlstack.h");
    b.getInstallStep().dependOn(&header_step.step);
    // 同时安装共享 ABI 头文件及其清单生成的常量头。
    const abi_header_step = b.addInstallFile(b.path("../zlstack-abi/include/zstack_abi.h"), "include/zstack_abi.h");
    b.getInstallStep().dependOn(&abi_header_step.step);
    const abi_contract_header_step = b.addInstallFile(b.path("../zlstack-abi/include/zstack_abi_contract.h"), "include/zstack_abi_contract.h");
    b.getInstallStep().dependOn(&abi_contract_header_step.step);

    // 测试
    const lib_tests = b.addTest(.{
        .root_module = lib_mod,
    });
    const run_lib_tests = b.addRunArtifact(lib_tests);
    const test_step = b.step("test", "Run SDK tests");

    const style_check = b.addSystemCommand(&.{ "python3", "zlstack-abi/tools/workspace/check_style.py", "--workspace-root", ".", "--project", "zlstack-sdk" });
    style_check.setCwd(b.path(".."));
    test_step.dependOn(&style_check.step);
    test_step.dependOn(&run_lib_tests.step);

    const sdk_probe_module = b.createModule(.{ .target = target, .optimize = optimize, .link_libc = true });
    sdk_probe_module.addIncludePath(b.path("include"));
    sdk_probe_module.addIncludePath(b.path("../zlstack-abi/include"));
    sdk_probe_module.addCSourceFile(.{ .file = b.path("tests/c_sdk_provider.c"), .flags = &.{ "-std=c11", "-Werror" } });
    sdk_probe_module.linkLibrary(lib);
    const sdk_probe = b.addExecutable(.{ .name = "sdk_c_provider_probe", .root_module = sdk_probe_module });
    const sdk_probe_run = b.addRunArtifact(sdk_probe);
    const sdk_c_step = b.step("test-c-sdk", "Link native SDK provider and check uninitialized/null contracts without a daemon");
    sdk_c_step.dependOn(&sdk_probe_run.step);
    test_step.dependOn(sdk_c_step);

    const c_abi_smoke_mod = b.createModule(.{ .target = target, .optimize = optimize, .link_libc = true });
    c_abi_smoke_mod.addIncludePath(b.path("include"));
    c_abi_smoke_mod.addIncludePath(b.path("../zlstack-abi/include"));
    c_abi_smoke_mod.addCSourceFile(.{ .file = b.path("tests/c_abi_smoke.c"), .flags = &.{ "-std=c11", "-Werror" } });
    const c_abi_smoke_exe = b.addExecutable(.{ .name = "c_abi_smoke", .root_module = c_abi_smoke_mod });
    const c_abi_smoke_run = b.addRunArtifact(c_abi_smoke_exe);
    const c_abi_smoke_step = b.step("test-c-abi", "Verify C ABI layout and struct alignments via static_assert");
    c_abi_smoke_step.dependOn(&c_abi_smoke_run.step);
    test_step.dependOn(c_abi_smoke_step);

    // 原生 C 示例：echo_server 直接链接 libzlstack_sdk
    const echo_mod = b.createModule(.{
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    echo_mod.addIncludePath(b.path("include"));
    echo_mod.addIncludePath(b.path("../zlstack-abi/include"));
    echo_mod.addCSourceFile(.{
        .file = b.path("bindings/c/examples/echo_server.c"),
        .language = .c,
    });
    echo_mod.linkLibrary(lib);
    const echo_exe = b.addExecutable(.{
        .name = "echo_server",
        .root_module = echo_mod,
    });
    b.installArtifact(echo_exe);

    const echo_step = b.step("example-echo", "Build native C zero-copy echo server");
    echo_step.dependOn(&echo_exe.step);

    const zlstack_lib_dir = b.option([]const u8, "zlstack-lib-dir", "Directory containing libzlstack") orelse {
        const fail = b.addFail("test-c and example-c require -Dzlstack-lib-dir=<directory containing libzlstack>");
        const c_test_step = b.step("test-c", "Compatibility alias for test-c-daemon (embedded provider)");
        c_test_step.dependOn(&fail.step);
        const daemon_test_step = b.step("test-c-daemon", "Run embedded libzlstack C smoke test");
        daemon_test_step.dependOn(&fail.step);
        const example_step = b.step("example-c", "Build C ABI example");
        example_step.dependOn(&fail.step);
        return;
    };

    // 嵌入式 provider 消费方会有意链接 libzlstack。原生 IPC
    // 消费方则由上面的 test-c-sdk 独立校验。
    const c_smoke_mod = b.createModule(.{
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    c_smoke_mod.addIncludePath(b.path("include"));
    c_smoke_mod.addIncludePath(b.path("../zlstack-abi/include"));
    c_smoke_mod.addLibraryPath(b.path(zlstack_lib_dir));
    c_smoke_mod.addRPath(b.path(zlstack_lib_dir));
    c_smoke_mod.linkSystemLibrary("zlstack", .{});
    c_smoke_mod.addCSourceFile(.{
        .file = b.path("tests/c_link_smoke.c"),
        .language = .c,
    });
    const c_smoke = b.addExecutable(.{
        .name = "c_link_smoke",
        .root_module = c_smoke_mod,
    });
    const run_c_smoke = b.addRunArtifact(c_smoke);
    run_c_smoke.setEnvironmentVariable("ZLSTACK_BACKEND", "tap");
    run_c_smoke.setEnvironmentVariable("ZLSTACK_ENABLE_AF_XDP", "0");
    const c_test_step = b.step("test-c", "Compatibility alias for test-c-daemon (embedded provider)");
    c_test_step.dependOn(&run_c_smoke.step);
    const daemon_test_step = b.step("test-c-daemon", "Run embedded libzlstack C smoke test");
    daemon_test_step.dependOn(&run_c_smoke.step);

    // C 最小示例：编译 bindings/c/examples/tcp_server.c，验证 public 头与库符号可链接
    const example_mod = b.createModule(.{
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    example_mod.addIncludePath(b.path("include"));
    example_mod.addIncludePath(b.path("../zlstack-abi/include"));
    example_mod.addLibraryPath(b.path(zlstack_lib_dir));
    example_mod.addRPath(b.path(zlstack_lib_dir));
    example_mod.linkSystemLibrary("zlstack", .{});
    example_mod.addCSourceFile(.{
        .file = b.path("bindings/c/examples/tcp_server.c"),
        .language = .c,
    });

    const example_exe = b.addExecutable(.{
        .name = "tcp_server_example",
        .root_module = example_mod,
    });
    b.installArtifact(example_exe);

    const example_step = b.step("example-c", "Build C ABI example");
    example_step.dependOn(&example_exe.step);
}

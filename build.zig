const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const ohos_sysroot = b.option([]const u8, "ohos-sysroot", "OpenHarmony native sysroot directory for OHOS targets");
    const tsan = b.option(bool, "tsan", "Build tests with ThreadSanitizer") orelse false;
    const is_ohos = target.result.abi == .ohos or target.result.abi == .ohoseabi;

    const wake_loop = b.dependency("wake_loop", .{
        .target = target,
        .optimize = optimize,
        .tsan = tsan,
        .@"ohos-sysroot" = if (is_ohos) ohos_sysroot else null,
    }).module("wake_loop");

    const portable_socket = b.addModule("portable_socket", .{
        .root_source_file = b.path("src/portable_socket.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    if (target.result.os.tag == .windows) {
        portable_socket.linkSystemLibrary("ws2_32", .{ .use_pkg_config = .no });
    }

    const test_client = b.addModule("portable_test_client", .{
        .root_source_file = b.path("src/test_client.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "portable_socket", .module = portable_socket }},
    });

    const transport = b.addModule("cdp_transport", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .sanitize_thread = if (tsan) true else null,
        .imports = &.{
            .{ .name = "wake_loop", .module = wake_loop },
            .{ .name = "portable_socket", .module = portable_socket },
        },
    });

    const tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/tests.zig"),
            .target = target,
            .optimize = optimize,
            .link_libc = true,
            .sanitize_thread = if (tsan) true else null,
            .imports = &.{
                .{ .name = "wake_loop", .module = wake_loop },
                .{ .name = "cdp_transport", .module = transport },
                .{ .name = "test_client", .module = test_client },
                .{ .name = "portable_socket", .module = portable_socket },
            },
        }),
    });
    const run_tests = b.addRunArtifact(tests);
    b.step("test", "Run CDP HTTP/WebSocket transport tests").dependOn(&run_tests.step);
    b.step("test-build", "Compile CDP HTTP/WebSocket transport tests without running them").dependOn(&tests.step);

    const example = b.addExecutable(.{
        .name = "echo-server",
        .root_module = b.createModule(.{
            .root_source_file = b.path("examples/echo_server.zig"),
            .target = target,
            .optimize = optimize,
            .link_libc = true,
            .imports = &.{
                .{ .name = "cdp_transport", .module = transport },
                .{ .name = "wake_loop", .module = wake_loop },
            },
        }),
    });
    b.step("check-example", "Compile the echo_server example without running it").dependOn(&example.step);
    const run_example = b.addRunArtifact(example);
    b.step("run-example", "Run the loopback echo_server example").dependOn(&run_example.step);

    const check_tests = b.step("check-tests", "Compile tests and examples for the selected target");
    check_tests.dependOn(&tests.step);
    check_tests.dependOn(&example.step);

    const fmt = b.addFmt(.{
        .paths = &.{
            b.path("src"),
            b.path("examples"),
            b.path("build.zig"),
            b.path("build.zig.zon"),
        },
        .check = false,
    });
    b.step("fmt", "Format Zig sources, examples, and manifests").dependOn(&fmt.step);

    const test_fmt = b.addFmt(.{
        .paths = &.{
            b.path("src"),
            b.path("examples"),
            b.path("build.zig"),
            b.path("build.zig.zon"),
        },
        .check = true,
    });
    b.step("test-fmt", "Check Zig formatting").dependOn(&test_fmt.step);
    b.step("check-fmt", "Alias for test-fmt").dependOn(&test_fmt.step);
}

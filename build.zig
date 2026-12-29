const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const ohos_sysroot = b.option([]const u8, "ohos-sysroot", "OpenHarmony native sysroot directory for OHOS targets");
    const tsan = b.option(bool, "tsan", "Build tests with ThreadSanitizer") orelse false;
    const enable_state_tcas = b.option(bool, "state-tcas", "Enable state_tcas lifecycle exploration, TLA+ lock, and ITF trace tests") orelse false;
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

    const fuzz_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/fuzz_tests.zig"),
            .target = target,
            .optimize = optimize,
            .link_libc = true,
            .sanitize_thread = if (tsan) true else null,
            .imports = &.{
                .{ .name = "cdp_transport", .module = transport },
            },
        }),
        .filters = &.{"fuzz "},
    });
    const run_fuzz = b.addRunArtifact(fuzz_tests);
    b.step("fuzz", "Run cdp_transport fuzz tests against seed corpora").dependOn(&run_fuzz.step);

    const test_state_tcas_step = b.step("test-state-tcas", "Run state_tcas lifecycle exploration, TLA+ lock, and ITF trace replay tests");
    const state_tcas_dep = if (enable_state_tcas) b.lazyDependency("state_tcas", .{
        .target = target,
        .optimize = optimize,
    }) else null;
    if (state_tcas_dep) |dep| {
        const state_tcas_mod = dep.module("state_tcas");
        const state_tcas_tests = b.addTest(.{
            .root_module = b.createModule(.{
                .root_source_file = b.path("src/state_tcas_lifecycle_harness.zig"),
                .target = target,
                .optimize = optimize,
                .link_libc = true,
                .sanitize_thread = if (tsan) true else null,
                .imports = &.{
                    .{ .name = "cdp_transport", .module = transport },
                    .{ .name = "state_tcas", .module = state_tcas_mod },
                },
            }),
        });
        const run_state_tcas = b.addRunArtifact(state_tcas_tests);
        run_state_tcas.setCwd(b.path("."));
        test_state_tcas_step.dependOn(&run_state_tcas.step);
    } else {
        const fail_step = b.addFail("state_tcas is disabled; pass -Dstate-tcas=true");
        test_state_tcas_step.dependOn(&fail_step.step);
    }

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

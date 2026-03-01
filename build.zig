const std = @import("std");

pub const AddModelOptions = @import("src/build_step.zig").AddModelOptions;
pub const TraceFormat = @import("src/build_step.zig").TraceFormat;

/// Add a Verilator model to the build graph.
///
/// This single call:
/// 1. Runs `verilator --cc` on the SystemVerilog sources
/// 2. Parses the generated V*.h header for signal definitions
/// 3. Auto-generates a C++ shim with extern "C" wrappers
/// 4. Compiles Verilator C++ output + shim with zig c++
/// 5. Returns a Zig module the caller can @import
pub fn addModel(b: *std.Build, opts: AddModelOptions) *std.Build.Module {
    return @import("src/build_step.zig").addModel(b, opts);
}

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    // Unit tests for the shim generator (no Verilator needed)
    const shim_gen_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/shim_gen.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    const run_shim_gen_tests = b.addRunArtifact(shim_gen_tests);

    // End-to-end test: compile a small SV module through the full pipeline
    const alu_mod = addModel(b, .{
        .name = "alu",
        .sources = &.{"test/fixtures/alu.sv"},
        .target = target,
        .optimize = optimize,
        .trace = true,
        .verilator_flags = &.{ "-Wall", "-Wno-UNUSEDSIGNAL" },
    });

    const counter_mod = addModel(b, .{
        .name = "counter",
        .sources = &.{"test/fixtures/counter.sv"},
        .target = target,
        .optimize = optimize,
        .trace = true,
    });

    const e2e_mod = b.createModule(.{
        .root_source_file = b.path("test/test_model.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "alu", .module = alu_mod },
            .{ .name = "counter", .module = counter_mod },
        },
    });

    const e2e_tests = b.addTest(.{ .root_module = e2e_mod });
    const run_e2e_tests = b.addRunArtifact(e2e_tests);

    // Top-level test step
    const test_step = b.step("test", "Run all tests");
    test_step.dependOn(&run_shim_gen_tests.step);
    test_step.dependOn(&run_e2e_tests.step);
}

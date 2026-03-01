const std = @import("std");
const shim_gen = @import("shim_gen.zig");

pub const AddModelOptions = struct {
    /// Module name (used for generated function prefixes).
    name: []const u8,
    /// SystemVerilog / Verilog source files to compile.
    sources: []const []const u8,
    /// Target to compile for (typically b.standardTargetOptions(.{})).
    target: std.Build.ResolvedTarget,
    /// Optimization level.
    optimize: std.builtin.OptimizeMode = .Debug,
    /// Enable VCD trace output.
    trace: bool = false,
    /// Extra Verilator flags (e.g. -Wall, -Wno-UNUSEDSIGNAL).
    verilator_flags: []const []const u8 = &.{},
    /// Verilator top module name (defaults to name).
    top_module: ?[]const u8 = null,
};

/// Add a Verilator model to the build graph. Returns a Zig module that can be
/// imported by test/executable steps.
pub fn addModel(b: *std.Build, opts: AddModelOptions) *std.Build.Module {
    const gen_step = VerilatorGenStep.create(b, opts);

    const zig_mod = b.createModule(.{
        .root_source_file = .{ .generated = .{ .file = &gen_step.zig_bindings_file } },
        .target = opts.target,
    });
    zig_mod.addObjectFile(.{ .generated = .{ .file = &gen_step.archive_file } });
    zig_mod.link_libcpp = true;

    return zig_mod;
}

/// Custom build step that runs the full Verilator pipeline and produces
/// a static archive + Zig bindings file.
const VerilatorGenStep = struct {
    step: std.Build.Step,
    opts: AddModelOptions,
    gen_dir: []const u8,

    // Generated file outputs (with proper dependency tracking)
    zig_bindings_file: std.Build.GeneratedFile,
    archive_file: std.Build.GeneratedFile,

    fn create(b: *std.Build, opts: AddModelOptions) *VerilatorGenStep {
        const self = b.allocator.create(VerilatorGenStep) catch @panic("OOM");
        const gen_dir = b.cache_root.join(b.allocator, &.{ "verilator-gen", opts.name }) catch @panic("OOM");

        self.* = .{
            .step = std.Build.Step.init(.{
                .id = .custom,
                .name = b.fmt("verilator-gen ({s})", .{opts.name}),
                .owner = b,
                .makeFn = make,
            }),
            .opts = opts,
            .gen_dir = gen_dir,
            .zig_bindings_file = .{ .step = &self.step },
            .archive_file = .{ .step = &self.step },
        };
        return self;
    }

    fn make(step: *std.Build.Step, _: std.Build.Step.MakeOptions) !void {
        const self: *VerilatorGenStep = @fieldParentPtr("step", step);
        const b = step.owner;
        const alloc = b.allocator;

        const gen_dir = self.gen_dir;
        const obj_dir = b.fmt("{s}/obj", .{gen_dir});
        const class_name = b.fmt("V{s}", .{self.opts.name});

        std.fs.cwd().makePath(gen_dir) catch |err| {
            return step.fail("Failed to create gen dir '{s}': {}", .{ gen_dir, err });
        };

        // 1. Run Verilator
        try runVerilator(step, alloc, obj_dir, self.opts);

        // 2. Parse the generated header
        const header_path = b.fmt("{s}/{s}.h", .{ obj_dir, class_name });
        const header_content = std.fs.cwd().readFileAlloc(alloc, header_path, 1024 * 1024) catch |err| {
            return step.fail("Failed to read header '{s}': {}", .{ header_path, err });
        };
        const signals = try shim_gen.parseHeader(alloc, header_content);

        // 3. Generate C++ shim
        const shim_content = try shim_gen.generateShim(alloc, self.opts.name, class_name, signals, self.opts.trace);
        const shim_path = b.fmt("{s}/{s}_shim.cpp", .{ gen_dir, self.opts.name });
        try std.fs.cwd().writeFile(.{ .sub_path = shim_path, .data = shim_content });

        // 4. Generate Zig bindings
        const zig_content = try shim_gen.generateZigBindings(alloc, self.opts.name, signals, self.opts.trace);
        const zig_path = b.fmt("{s}/{s}.zig", .{ gen_dir, self.opts.name });
        try std.fs.cwd().writeFile(.{ .sub_path = zig_path, .data = zig_content });

        // 5. Collect all C++ sources
        var cpp_sources: std.ArrayList([]const u8) = .empty;
        {
            var dir = try std.fs.cwd().openDir(obj_dir, .{ .iterate = true });
            defer dir.close();
            var iter = dir.iterate();
            while (try iter.next()) |entry| {
                if (entry.kind == .file and std.mem.endsWith(u8, entry.name, ".cpp")) {
                    try cpp_sources.append(alloc, b.fmt("{s}/{s}", .{ obj_dir, entry.name }));
                }
            }
        }
        try cpp_sources.append(alloc, shim_path);
        try cpp_sources.append(alloc, "/usr/share/verilator/include/verilated.cpp");
        try cpp_sources.append(alloc, "/usr/share/verilator/include/verilated_threads.cpp");
        if (self.opts.trace) {
            try cpp_sources.append(alloc, "/usr/share/verilator/include/verilated_vcd_c.cpp");
        }

        // 6. Compile each .cpp → .o
        var obj_files: std.ArrayList([]const u8) = .empty;
        for (cpp_sources.items) |src| {
            const basename = std.fs.path.stem(src);
            const obj_file = b.fmt("{s}/{s}.o", .{ gen_dir, basename });
            try obj_files.append(alloc, obj_file);
            try compileCpp(step, alloc, src, obj_file, obj_dir);
        }

        // 7. Create static archive
        const archive_path = b.fmt("{s}/lib{s}_verilated.a", .{ gen_dir, self.opts.name });
        try createArchive(step, alloc, archive_path, obj_files.items);

        // Set generated file paths so dependent steps can find them
        self.zig_bindings_file.path = zig_path;
        self.archive_file.path = archive_path;
    }

    fn runVerilator(step: *std.Build.Step, alloc: std.mem.Allocator, obj_dir: []const u8, opts: AddModelOptions) !void {
        var args: std.ArrayList([]const u8) = .empty;
        try args.appendSlice(alloc, &.{ "verilator", "--cc", "-Mdir", obj_dir });
        if (opts.trace) try args.append(alloc, "--trace");
        for (opts.verilator_flags) |flag| try args.append(alloc, flag);
        if (opts.top_module) |top| {
            try args.append(alloc, "--top-module");
            try args.append(alloc, top);
        }
        for (opts.sources) |src| try args.append(alloc, src);

        var proc = std.process.Child.init(args.items, alloc);
        proc.stderr_behavior = .Pipe;
        proc.stdout_behavior = .Pipe;
        try proc.spawn();
        const result = try proc.wait();
        if (result.Exited != 0) {
            const stderr = try proc.stderr.?.readToEndAlloc(alloc, 1024 * 1024);
            return step.fail("Verilator failed (exit {d}):\n{s}", .{ result.Exited, stderr });
        }
    }

    fn compileCpp(step: *std.Build.Step, alloc: std.mem.Allocator, src: []const u8, obj_file: []const u8, include_dir: []const u8) !void {
        const zig_exe = step.owner.graph.zig_exe;
        var args: std.ArrayList([]const u8) = .empty;
        try args.appendSlice(alloc, &.{
            zig_exe,       "c++",
            "-c",
            "-std=c++20",  "-O2",
            "-fPIC",
            std.fmt.allocPrint(alloc, "-I{s}", .{include_dir}) catch @panic("OOM"),
            "-I/usr/share/verilator/include",
            "-I/usr/share/verilator/include/vltstd",
            "-o",
            obj_file,
            src,
        });

        var proc = std.process.Child.init(args.items, alloc);
        proc.stderr_behavior = .Pipe;
        proc.stdout_behavior = .Pipe;
        try proc.spawn();
        const result = try proc.wait();
        if (result.Exited != 0) {
            const stderr = try proc.stderr.?.readToEndAlloc(alloc, 1024 * 1024);
            return step.fail("c++ compile failed for '{s}' (exit {d}):\n{s}", .{ src, result.Exited, stderr });
        }
    }

    fn createArchive(step: *std.Build.Step, alloc: std.mem.Allocator, archive_path: []const u8, obj_files: []const []const u8) !void {
        var args: std.ArrayList([]const u8) = .empty;
        try args.appendSlice(alloc, &.{ "ar", "rcs", archive_path });
        try args.appendSlice(alloc, obj_files);

        var proc = std.process.Child.init(args.items, alloc);
        proc.stderr_behavior = .Pipe;
        proc.stdout_behavior = .Pipe;
        try proc.spawn();
        const result = try proc.wait();
        if (result.Exited != 0) {
            const stderr = try proc.stderr.?.readToEndAlloc(alloc, 1024 * 1024);
            return step.fail("ar failed (exit {d}):\n{s}", .{ result.Exited, stderr });
        }
    }
};

const std = @import("std");

/// Signal direction parsed from VL_IN* / VL_OUT* / VL_INOUT* / VL_SIG* macros.
pub const Direction = enum {
    input,
    output,
    inout,
    internal,
};

/// C type width parsed from the macro suffix (8, 16, 32, 64, W).
pub const CType = enum {
    cdata, // uint8_t  — VL_IN8/VL_OUT8
    sdata, // uint16_t — VL_IN16/VL_OUT16
    idata, // uint32_t — VL_IN/VL_OUT (no suffix)
    qdata, // uint64_t — VL_IN64/VL_OUT64
    wdata, // uint32_t[] — VL_INW/VL_OUTW

    pub fn cTypeName(self: CType) []const u8 {
        return switch (self) {
            .cdata => "uint8_t",
            .sdata => "uint16_t",
            .idata => "uint32_t",
            .qdata => "uint64_t",
            .wdata => "uint32_t",
        };
    }
};

/// A single signal parsed from a Verilator header.
pub const Signal = struct {
    name: []const u8,
    direction: Direction,
    c_type: CType,
    high_bit: u32,
    low_bit: u32,
    /// Only meaningful for WData — number of 32-bit words.
    words: u32,
};

/// Parse a Verilator-generated header and extract all port signals.
/// Returns an allocated slice of Signal structs.
pub fn parseHeader(allocator: std.mem.Allocator, header_content: []const u8) ![]Signal {
    var signals: std.ArrayList(Signal) = .empty;
    errdefer {
        for (signals.items) |s| allocator.free(s.name);
        signals.deinit(allocator);
    }

    var lines = std.mem.splitScalar(u8, header_content, '\n');
    while (lines.next()) |line| {
        const trimmed = std.mem.trim(u8, line, " \t\r");
        if (parseSignalLine(allocator, trimmed)) |signal| {
            try signals.append(allocator, signal);
        } else |_| {
            // Not a signal line, skip.
        }
    }

    return signals.toOwnedSlice(allocator);
}

/// Try to parse a single line as a VL_IN*/VL_OUT*/VL_INOUT*/VL_SIG* signal declaration.
fn parseSignalLine(allocator: std.mem.Allocator, line: []const u8) !Signal {
    // Match patterns like:
    //   VL_IN8(&name,7,0);      VL_OUT16(&name,15,0);
    //   VL_INOUT8(&name,7,0);   VL_SIG16(&name,15,0);
    //   VL_INW(&name,127,0,4);  VL_SIGW(&name,127,0,4);

    const direction: Direction, const c_type: CType, const rest = blk: {
        // VL_IN* (input ports)
        if (startsWith(line, "VL_IN8(")) break :blk .{ Direction.input, CType.cdata, line["VL_IN8(".len..] };
        if (startsWith(line, "VL_IN16(")) break :blk .{ Direction.input, CType.sdata, line["VL_IN16(".len..] };
        if (startsWith(line, "VL_IN64(")) break :blk .{ Direction.input, CType.qdata, line["VL_IN64(".len..] };
        if (startsWith(line, "VL_INW(")) break :blk .{ Direction.input, CType.wdata, line["VL_INW(".len..] };
        // VL_OUT* (output ports)
        if (startsWith(line, "VL_OUT8(")) break :blk .{ Direction.output, CType.cdata, line["VL_OUT8(".len..] };
        if (startsWith(line, "VL_OUT16(")) break :blk .{ Direction.output, CType.sdata, line["VL_OUT16(".len..] };
        if (startsWith(line, "VL_OUT64(")) break :blk .{ Direction.output, CType.qdata, line["VL_OUT64(".len..] };
        if (startsWith(line, "VL_OUTW(")) break :blk .{ Direction.output, CType.wdata, line["VL_OUTW(".len..] };
        // VL_INOUT* (bidirectional ports)
        if (startsWith(line, "VL_INOUT8(")) break :blk .{ Direction.inout, CType.cdata, line["VL_INOUT8(".len..] };
        if (startsWith(line, "VL_INOUT16(")) break :blk .{ Direction.inout, CType.sdata, line["VL_INOUT16(".len..] };
        if (startsWith(line, "VL_INOUT64(")) break :blk .{ Direction.inout, CType.qdata, line["VL_INOUT64(".len..] };
        if (startsWith(line, "VL_INOUTW(")) break :blk .{ Direction.inout, CType.wdata, line["VL_INOUTW(".len..] };
        // VL_SIG* (internal signals via /*verilator public*/)
        if (startsWith(line, "VL_SIG8(")) break :blk .{ Direction.internal, CType.cdata, line["VL_SIG8(".len..] };
        if (startsWith(line, "VL_SIG16(")) break :blk .{ Direction.internal, CType.sdata, line["VL_SIG16(".len..] };
        if (startsWith(line, "VL_SIG64(")) break :blk .{ Direction.internal, CType.qdata, line["VL_SIG64(".len..] };
        if (startsWith(line, "VL_SIGW(")) break :blk .{ Direction.internal, CType.wdata, line["VL_SIGW(".len..] };
        // No-suffix variants (32-bit IData) — must check after suffixed variants to avoid false match.
        if (startsWith(line, "VL_IN(")) break :blk .{ Direction.input, CType.idata, line["VL_IN(".len..] };
        if (startsWith(line, "VL_OUT(")) break :blk .{ Direction.output, CType.idata, line["VL_OUT(".len..] };
        if (startsWith(line, "VL_INOUT(")) break :blk .{ Direction.inout, CType.idata, line["VL_INOUT(".len..] };
        if (startsWith(line, "VL_SIG(")) break :blk .{ Direction.internal, CType.idata, line["VL_SIG(".len..] };
        return error.NotASignalLine;
    };

    // rest is now: "&name,7,0);" or "&name,127,0,4);"
    // Skip the '&'
    if (rest.len == 0 or rest[0] != '&') return error.NotASignalLine;
    const after_amp = rest[1..];

    // Parse name (up to first comma)
    const name_end = std.mem.indexOfScalar(u8, after_amp, ',') orelse return error.NotASignalLine;
    const name = after_amp[0..name_end];

    // Parse high bit
    const after_name = after_amp[name_end + 1 ..];
    const high_end = std.mem.indexOfScalar(u8, after_name, ',') orelse return error.NotASignalLine;
    const high_bit = std.fmt.parseInt(u32, after_name[0..high_end], 10) catch return error.NotASignalLine;

    // Parse low bit (and optionally words for WData)
    const after_high = after_name[high_end + 1 ..];
    var low_bit: u32 = undefined;
    var words: u32 = 0;

    if (c_type == .wdata) {
        // Format: low,words);
        const low_end = std.mem.indexOfScalar(u8, after_high, ',') orelse return error.NotASignalLine;
        low_bit = std.fmt.parseInt(u32, after_high[0..low_end], 10) catch return error.NotASignalLine;
        const after_low = after_high[low_end + 1 ..];
        const words_end = std.mem.indexOfScalar(u8, after_low, ')') orelse return error.NotASignalLine;
        words = std.fmt.parseInt(u32, after_low[0..words_end], 10) catch return error.NotASignalLine;
    } else {
        // Format: low);
        const low_end = std.mem.indexOfAny(u8, after_high, ");") orelse return error.NotASignalLine;
        low_bit = std.fmt.parseInt(u32, after_high[0..low_end], 10) catch return error.NotASignalLine;
    }

    return .{
        .name = try allocator.dupe(u8, name),
        .direction = direction,
        .c_type = c_type,
        .high_bit = high_bit,
        .low_bit = low_bit,
        .words = words,
    };
}

pub const TraceFormat = enum { vcd, fst };

/// Generate the C++ shim source code for a given module.
pub fn generateShim(
    allocator: std.mem.Allocator,
    module_name: []const u8,
    class_name: []const u8,
    signals: []const Signal,
    trace_enabled: bool,
    trace_format: TraceFormat,
) ![]const u8 {
    var buf: std.ArrayList(u8) = .empty;
    const w = buf.writer(allocator);

    try w.print(
        \\// GENERATED by zig-verilator — do not edit
        \\#include "{s}.h"
        \\#include <verilated.h>
        \\
    , .{class_name});

    if (trace_enabled) {
        try w.print("#include <{s}>\n", .{switch (trace_format) {
            .vcd => "verilated_vcd_c.h",
            .fst => "verilated_fst_c.h",
        }});
    }

    try w.print(
        \\
        \\extern "C" {{
        \\
        \\// Lifecycle
        \\void* {s}_new(void) {{
        \\    auto ctx = new VerilatedContext;
        \\    ctx->traceEverOn(true);
        \\    return new {s}{{ctx}};
        \\}}
        \\
        \\void {s}_delete(void* model) {{
        \\    auto m = static_cast<{s}*>(model);
        \\    auto ctx = m->contextp();
        \\    delete m;
        \\    delete ctx;
        \\}}
        \\
        \\void {s}_eval(void* model) {{
        \\    static_cast<{s}*>(model)->eval();
        \\}}
        \\
        \\void {s}_final(void* model) {{
        \\    static_cast<{s}*>(model)->final();
        \\}}
        \\
        \\// Simulation control
        \\bool {s}_got_finish(void* model) {{
        \\    return static_cast<{s}*>(model)->contextp()->gotFinish();
        \\}}
        \\
        \\uint64_t {s}_time(void* model) {{
        \\    return static_cast<{s}*>(model)->contextp()->time();
        \\}}
        \\
        \\void {s}_time_inc(void* model, uint64_t amount) {{
        \\    static_cast<{s}*>(model)->contextp()->timeInc(amount);
        \\}}
        \\
    , .{
        module_name, class_name,       // new
        module_name, class_name,       // delete
        module_name, class_name,       // eval
        module_name, class_name,       // final
        module_name, class_name,       // got_finish
        module_name, class_name,       // time
        module_name, class_name,       // time_inc
    });

    // Signal getters
    for (signals) |sig| {
        if (sig.c_type == .wdata) {
            // Wide signals: return pointer
            try w.print(
                \\
                \\const uint32_t* {s}_get_{s}(void* model) {{
                \\    return static_cast<{s}*>(model)->{s};
                \\}}
                \\
            , .{ module_name, sig.name, class_name, sig.name });
        } else {
            try w.print(
                \\
                \\{s} {s}_get_{s}(void* model) {{
                \\    return static_cast<{s}*>(model)->{s};
                \\}}
                \\
            , .{ sig.c_type.cTypeName(), module_name, sig.name, class_name, sig.name });
        }
    }

    // Signal setters
    for (signals) |sig| {
        if (sig.c_type == .wdata) {
            try w.print(
                \\
                \\void {s}_set_{s}(void* model, const uint32_t* v) {{
                \\    for (int i = 0; i < {d}; i++) static_cast<{s}*>(model)->{s}[i] = v[i];
                \\}}
                \\
            , .{ module_name, sig.name, sig.words, class_name, sig.name });
        } else {
            try w.print(
                \\
                \\void {s}_set_{s}(void* model, {s} v) {{
                \\    static_cast<{s}*>(model)->{s} = v;
                \\}}
                \\
            , .{ module_name, sig.name, sig.c_type.cTypeName(), class_name, sig.name });
        }
    }

    // Waveform tracing
    if (trace_enabled) {
        const trace_class = switch (trace_format) {
            .vcd => "VerilatedVcdC",
            .fst => "VerilatedFstC",
        };
        try w.print(
            \\
            \\// Waveform tracing ({s})
            \\void* {s}_trace_new(void) {{
            \\    return new {s};
            \\}}
            \\
            \\void {s}_trace_open(void* t, const char* filename) {{
            \\    static_cast<{s}*>(t)->open(filename);
            \\}}
            \\
            \\void {s}_trace_dump(void* t, uint64_t time) {{
            \\    static_cast<{s}*>(t)->dump(time);
            \\}}
            \\
            \\void {s}_trace_close(void* t) {{
            \\    static_cast<{s}*>(t)->close();
            \\    delete static_cast<{s}*>(t);
            \\}}
            \\
            \\void {s}_trace_register(void* model, void* t) {{
            \\    static_cast<{s}*>(model)->trace(static_cast<{s}*>(t), 99);
            \\}}
            \\
        , .{ trace_class, module_name, trace_class, module_name, trace_class, module_name, trace_class, module_name, trace_class, trace_class, module_name, class_name, trace_class });
    }

    try w.writeAll(
        \\
        \\} // extern "C"
        \\
    );

    return buf.toOwnedSlice(allocator);
}

/// Generate a Zig source file that declares extern fns for the shim.
/// `clock_name` is the name of the clock signal (e.g. "clk") — if non-null,
/// a `tick()` method is generated that toggles it. Pass null for combinational modules.
pub fn generateZigBindings(
    allocator: std.mem.Allocator,
    module_name: []const u8,
    signals: []const Signal,
    trace_enabled: bool,
    clock_name: ?[]const u8,
) ![]const u8 {
    var buf: std.ArrayList(u8) = .empty;
    const w = buf.writer(allocator);

    try w.writeAll(
        \\// GENERATED by zig-verilator — do not edit
        \\const std = @import("std");
        \\
        \\
    );

    // Signal enum
    try w.writeAll("pub const Signal = enum {\n");
    for (signals) |sig| {
        try w.print("    {s},\n", .{sig.name});
    }
    try w.writeAll("};\n\n");

    // Signal metadata
    try w.writeAll("pub const SignalInfo = struct { direction: enum { input, output, inout, internal }, width: u32 };\n\n");
    try w.writeAll("pub const signal_info = [_]struct { signal: Signal, info: SignalInfo }{\n");
    for (signals) |sig| {
        try w.print("    .{{ .signal = .{s}, .info = .{{ .direction = .{s}, .width = {d} }} }},\n", .{
            sig.name,
            @tagName(sig.direction),
            sig.high_bit - sig.low_bit + 1,
        });
    }
    try w.writeAll("};\n\n");

    // Extern function declarations
    try w.print(
        \\extern fn {s}_new() ?*anyopaque;
        \\extern fn {s}_delete(*anyopaque) void;
        \\extern fn {s}_eval(*anyopaque) void;
        \\extern fn {s}_final(*anyopaque) void;
        \\extern fn {s}_got_finish(*anyopaque) bool;
        \\extern fn {s}_time(*anyopaque) u64;
        \\extern fn {s}_time_inc(*anyopaque, u64) void;
        \\
    , .{ module_name, module_name, module_name, module_name, module_name, module_name, module_name });

    // Signal getter/setter externs
    for (signals) |sig| {
        if (sig.c_type == .wdata) {
            try w.print("extern fn {s}_get_{s}(*anyopaque) [*]const u32;\n", .{ module_name, sig.name });
            try w.print("extern fn {s}_set_{s}(*anyopaque, [*]const u32) void;\n", .{ module_name, sig.name });
        } else {
            const zig_type = zigType(sig.c_type);
            try w.print("extern fn {s}_get_{s}(*anyopaque) {s};\n", .{ module_name, sig.name, zig_type });
            try w.print("extern fn {s}_set_{s}(*anyopaque, {s}) void;\n", .{ module_name, sig.name, zig_type });
        }
    }

    if (trace_enabled) {
        try w.print(
            \\extern fn {s}_trace_new() ?*anyopaque;
            \\extern fn {s}_trace_open(*anyopaque, [*:0]const u8) void;
            \\extern fn {s}_trace_dump(*anyopaque, u64) void;
            \\extern fn {s}_trace_close(*anyopaque) void;
            \\extern fn {s}_trace_register(*anyopaque, *anyopaque) void;
            \\
        , .{ module_name, module_name, module_name, module_name, module_name });
    }

    // Model struct
    try w.print(
        \\
        \\pub const Model = struct {{
        \\    handle: *anyopaque,
        \\    trace_handle: ?*anyopaque = null,
        \\    tick_count: u64 = 0,
        \\    trace_file: ?[*:0]const u8 = null,
        \\
        \\    pub const name = "{s}";
        \\
        \\    pub const Options = struct {{
        \\        trace_file: ?[*:0]const u8 = null,
        \\    }};
        \\
    , .{module_name});

    if (trace_enabled) {
        try w.print(
            \\
            \\    pub fn init(opts: Options) !Model {{
            \\        const handle = {s}_new() orelse return error.VerilatorInitFailed;
            \\        var self = Model{{ .handle = handle, .trace_file = opts.trace_file }};
            \\        if (opts.trace_file) |filename| {{
            \\            const trace = {s}_trace_new() orelse return error.TraceInitFailed;
            \\            {s}_trace_register(handle, trace);
            \\            {s}_trace_open(trace, filename);
            \\            self.trace_handle = trace;
            \\        }}
            \\
        , .{ module_name, module_name, module_name, module_name });
        // For clocked modules, do an initial eval with clk=0 so Verilator
        // can detect the first posedge correctly.
        if (clock_name) |clk| {
            try w.print(
                \\        self.set(.{s}, 0);
                \\        self.eval();
                \\
            , .{clk});
        }
        try w.writeAll(
            \\        return self;
            \\    }
            \\
        );
    } else {
        try w.print(
            \\
            \\    pub fn init(opts: Options) !Model {{
            \\        _ = opts;
            \\        const handle = {s}_new() orelse return error.VerilatorInitFailed;
            \\
        , .{module_name});
        // For clocked modules, do an initial eval with clk=0 so Verilator
        // can detect the first posedge correctly.
        if (clock_name) |clk| {
            try w.print(
                \\        const self = Model{{ .handle = handle }};
                \\        self.set(.{s}, 0);
                \\        self.eval();
                \\        return self;
                \\    }}
                \\
            , .{clk});
        } else {
            try w.writeAll(
                \\        return Model{ .handle = handle };
                \\    }
                \\
            );
        }
    }

    try w.print(
        \\
        \\    pub fn deinit(self: *Model) void {{
        \\        self.printReport();
        \\
    , .{});

    if (trace_enabled) {
        try w.print(
            \\        if (self.trace_handle) |trace| {{
            \\            {s}_trace_close(trace);
            \\        }}
            \\
        , .{module_name});
    }

    try w.print(
        \\        {s}_final(self.handle);
        \\        {s}_delete(self.handle);
        \\        self.handle = undefined;
        \\    }}
        \\
    , .{ module_name, module_name });

    // eval
    try w.print(
        \\
        \\    pub fn eval(self: *Model) void {{
        \\        {s}_eval(self.handle);
        \\
    , .{module_name});

    if (trace_enabled) {
        try w.print(
            \\        if (self.trace_handle) |trace| {{
            \\            {s}_trace_dump(trace, {s}_time(self.handle));
            \\        }}
            \\
        , .{ module_name, module_name });
    }

    try w.writeAll(
        \\    }
        \\
    );

    // tick (for clocked modules — only generated when a clock signal is detected)
    if (clock_name) |clk| {
        try w.print(
            \\
            \\    pub fn tick(self: *Model) void {{
            \\        self.set(.{s}, 1);
            \\        {s}_time_inc(self.handle, 5);
            \\        self.eval();
            \\        self.set(.{s}, 0);
            \\        {s}_time_inc(self.handle, 5);
            \\        self.eval();
            \\        self.tick_count += 1;
            \\    }}
            \\
        , .{ clk, module_name, clk, module_name });
    }

    // Simulation control
    try w.print(
        \\
        \\    pub fn gotFinish(self: *const Model) bool {{
        \\        return {s}_got_finish(self.handle);
        \\    }}
        \\
        \\    pub fn time(self: *const Model) u64 {{
        \\        return {s}_time(self.handle);
        \\    }}
        \\
        \\    pub fn timeInc(self: *Model, amount: u64) void {{
        \\        {s}_time_inc(self.handle, amount);
        \\    }}
        \\
        \\    /// Manually increment the tick counter. Useful for modules with manual
        \\    /// clock control (e.g. multi-clock designs where `tick()` is not generated).
        \\    pub fn incTick(self: *Model) void {{
        \\        self.tick_count += 1;
        \\    }}
        \\
    , .{ module_name, module_name, module_name });

    // get/set using comptime switch
    try w.writeAll(
        \\
        \\    pub fn get(self: *const Model, comptime signal: Signal) u64 {
        \\        return switch (signal) {
        \\
    );
    for (signals) |sig| {
        if (sig.c_type == .wdata) {
            try w.print("            .{s} => @compileError(\"use getWide() for wide signals\"),\n", .{sig.name});
        } else {
            try w.print("            .{s} => @intCast({s}_get_{s}(self.handle)),\n", .{ sig.name, module_name, sig.name });
        }
    }
    try w.writeAll(
        \\        };
        \\    }
        \\
    );

    try w.writeAll(
        \\
        \\    pub fn set(self: *Model, comptime signal: Signal, value: anytype) void {
        \\        const v = if (@TypeOf(value) == comptime_int)
        \\            @as(u64, value)
        \\        else
        \\            @as(u64, @intCast(value));
        \\        switch (signal) {
        \\
    );
    for (signals) |sig| {
        if (sig.c_type == .wdata) {
            try w.print("            .{s} => @compileError(\"use setWide() for wide signals\"),\n", .{sig.name});
        } else {
            const zig_type = zigType(sig.c_type);
            try w.print("            .{s} => {s}_set_{s}(self.handle, @intCast(@as({s}, @truncate(v)))),\n", .{ sig.name, module_name, sig.name, zig_type });
        }
    }
    try w.writeAll(
        \\        }
        \\    }
        \\
    );

    // Generate getWide/setWide if any wdata signals exist
    var has_wdata = false;
    for (signals) |sig| {
        if (sig.c_type == .wdata) {
            has_wdata = true;
            break;
        }
    }

    if (has_wdata) {
        try w.writeAll(
            \\
            \\    pub fn getWide(self: *const Model, comptime signal: Signal) [*]const u32 {
            \\        return switch (signal) {
            \\
        );
        for (signals) |sig| {
            if (sig.c_type == .wdata) {
                try w.print("            .{s} => {s}_get_{s}(self.handle),\n", .{ sig.name, module_name, sig.name });
            } else {
                try w.print("            .{s} => @compileError(\"use get() for scalar signals\"),\n", .{sig.name});
            }
        }
        try w.writeAll(
            \\        };
            \\    }
            \\
        );

        try w.writeAll(
            \\
            \\    pub fn setWide(self: *Model, comptime signal: Signal, value: [*]const u32) void {
            \\        switch (signal) {
            \\
        );
        for (signals) |sig| {
            if (sig.c_type == .wdata) {
                try w.print("            .{s} => {s}_set_{s}(self.handle, value),\n", .{ sig.name, module_name, sig.name });
            } else {
                try w.print("            .{s} => @compileError(\"use set() for scalar signals\"),\n", .{sig.name});
            }
        }
        try w.writeAll(
            \\        }
            \\    }
            \\
        );
    }

    // printReport — summary to stderr (visible through Zig test runner)
    try w.writeAll(
        \\
        \\    /// Print a simulation summary to stderr. Useful at the end of a test
        \\    /// to show cycle count and trace file location.
        \\    pub fn printReport(self: *const Model) void {
        \\        if (self.trace_file) |tf| {
        \\            std.debug.print("[{s}] {d} cycles, trace: {s}\n", .{ name, self.tick_count, tf });
        \\        } else {
        \\            std.debug.print("[{s}] {d} cycles\n", .{ name, self.tick_count });
        \\        }
        \\    }
        \\};
        \\
    );

    return buf.toOwnedSlice(allocator);
}

fn zigType(c_type: CType) []const u8 {
    return switch (c_type) {
        .cdata => "u8",
        .sdata => "u16",
        .idata => "u32",
        .qdata => "u64",
        .wdata => "u32", // pointer case handled separately
    };
}

fn startsWith(haystack: []const u8, prefix: []const u8) bool {
    return std.mem.startsWith(u8, haystack, prefix);
}

// ============================================================================
// Tests
// ============================================================================

test "parse VL_IN8 signal" {
    const line = "    VL_IN8(&a,7,0);";
    const trimmed = std.mem.trim(u8, line, " \t\r");
    const signal = try parseSignalLine(std.testing.allocator, trimmed);
    defer std.testing.allocator.free(signal.name);
    try std.testing.expectEqualStrings("a", signal.name);
    try std.testing.expectEqual(Direction.input, signal.direction);
    try std.testing.expectEqual(CType.cdata, signal.c_type);
    try std.testing.expectEqual(7, signal.high_bit);
    try std.testing.expectEqual(0, signal.low_bit);
}

test "parse VL_OUT8 signal" {
    const line = "    VL_OUT8(&result,7,0);";
    const trimmed = std.mem.trim(u8, line, " \t\r");
    const signal = try parseSignalLine(std.testing.allocator, trimmed);
    defer std.testing.allocator.free(signal.name);
    try std.testing.expectEqualStrings("result", signal.name);
    try std.testing.expectEqual(Direction.output, signal.direction);
}

test "parse VL_OUT8 with smaller range" {
    const line = "    VL_OUT8(&flags_out,3,0);";
    const trimmed = std.mem.trim(u8, line, " \t\r");
    const signal = try parseSignalLine(std.testing.allocator, trimmed);
    defer std.testing.allocator.free(signal.name);
    try std.testing.expectEqualStrings("flags_out", signal.name);
    try std.testing.expectEqual(3, signal.high_bit);
    try std.testing.expectEqual(0, signal.low_bit);
}

test "reject non-signal line" {
    const line = "class Valu : public VerilatedModel {";
    try std.testing.expectError(error.NotASignalLine, parseSignalLine(std.testing.allocator, line));
}

test "parse full ALU header" {
    const header =
        \\// Verilated -*- C++ -*-
        \\#ifndef VERILATED_VALU_H_
        \\#define VERILATED_VALU_H_
        \\#include "verilated.h"
        \\class Valu VL_NOT_FINAL : public VerilatedModel {
        \\  public:
        \\    VL_IN8(&a,7,0);
        \\    VL_IN8(&b,7,0);
        \\    VL_IN8(&flags_in,3,0);
        \\    VL_IN8(&op,4,0);
        \\    VL_IN8(&bit_sel,2,0);
        \\    VL_OUT8(&result,7,0);
        \\    VL_OUT8(&flags_out,3,0);
        \\};
        \\#endif
    ;

    const signals = try parseHeader(std.testing.allocator, header);
    defer {
        for (signals) |s| std.testing.allocator.free(s.name);
        std.testing.allocator.free(signals);
    }

    try std.testing.expectEqual(@as(usize, 7), signals.len);
    try std.testing.expectEqualStrings("a", signals[0].name);
    try std.testing.expectEqualStrings("flags_out", signals[6].name);
    try std.testing.expectEqual(Direction.output, signals[6].direction);
}

test "generate shim" {
    const signals = &[_]Signal{
        .{ .name = "a", .direction = .input, .c_type = .cdata, .high_bit = 7, .low_bit = 0, .words = 0 },
        .{ .name = "result", .direction = .output, .c_type = .cdata, .high_bit = 7, .low_bit = 0, .words = 0 },
    };

    const shim = try generateShim(std.testing.allocator, "alu", "Valu", signals, false, .vcd);
    defer std.testing.allocator.free(shim);

    try std.testing.expect(std.mem.indexOf(u8, shim, "extern \"C\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, shim, "alu_new") != null);
    try std.testing.expect(std.mem.indexOf(u8, shim, "alu_get_a") != null);
    try std.testing.expect(std.mem.indexOf(u8, shim, "alu_set_a") != null);
    try std.testing.expect(std.mem.indexOf(u8, shim, "alu_get_result") != null);
}

test "generate zig bindings" {
    const signals = &[_]Signal{
        .{ .name = "a", .direction = .input, .c_type = .cdata, .high_bit = 7, .low_bit = 0, .words = 0 },
        .{ .name = "result", .direction = .output, .c_type = .cdata, .high_bit = 7, .low_bit = 0, .words = 0 },
    };

    const zig_src = try generateZigBindings(std.testing.allocator, "alu", signals, false, null);
    defer std.testing.allocator.free(zig_src);

    try std.testing.expect(std.mem.indexOf(u8, zig_src, "pub const Signal = enum") != null);
    try std.testing.expect(std.mem.indexOf(u8, zig_src, "pub const Model = struct") != null);
    try std.testing.expect(std.mem.indexOf(u8, zig_src, "alu_new") != null);
}

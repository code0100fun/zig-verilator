# zig-verilator

A Zig build system integration for [Verilator](https://www.veripool.org/verilator/) that auto-generates typed Zig bindings from SystemVerilog modules. Write your HDL testbenches in Zig instead of C++.

```zig
const alu = @import("alu");

test "ADD" {
    var dut = try alu.Model.init(.{});
    defer dut.deinit();

    dut.set(.op, 0);
    dut.set(.a, 0x10);
    dut.set(.b, 0x20);
    dut.eval();

    try std.testing.expectEqual(@as(u64, 0x30), dut.get(.result));
}
```

## How it works

A single `addModel()` call in your `build.zig`:

1. Runs `verilator --cc` on your SystemVerilog sources
2. Parses the generated `V*.h` header for signal definitions (`VL_IN*`/`VL_OUT*`/`VL_INOUT*`/`VL_SIG*`)
3. Auto-generates a C++ `extern "C"` shim with typed getters/setters
4. Compiles Verilator C++ output + shim with `zig c++`
5. Returns a Zig module with a `Model` struct you can `@import`

No manual C++ wrapper code. No FFI boilerplate.

## Prerequisites

- **Zig 0.15+** (dev builds or release)
- **Verilator 5.x** (on PATH)

## Quick start

### 1. Add the dependency

```sh
zig fetch --save git+https://github.com/your-username/zig-verilator
```

### 2. Use in your `build.zig`

```zig
const std = @import("std");
const verilator = @import("zig-verilator");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const alu = verilator.addModel(b, .{
        .name = "alu",
        .sources = &.{"rtl/alu.sv"},
        .target = target,
        .optimize = optimize,
        .trace = true,
    });

    const tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("test/tb_alu.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "alu", .module = alu },
            },
        }),
    });

    b.step("test", "Run testbenches").dependOn(&b.addRunArtifact(tests).step);
}
```

### 3. Write a testbench

```zig
const std = @import("std");
const alu = @import("alu");

test "ADD 0x10 + 0x20 = 0x30" {
    var dut = try alu.Model.init(.{});
    defer dut.deinit();

    dut.set(.a, 0x10);
    dut.set(.b, 0x20);
    dut.set(.op, 0);
    dut.eval();

    try std.testing.expectEqual(@as(u64, 0x30), dut.get(.result));
}
```

### 4. Run

```sh
zig build test
```

## API

### `addModel` options

| Option | Type | Default | Description |
|---|---|---|---|
| `name` | `[]const u8` | required | Module name (used for generated prefixes) |
| `sources` | `[]const []const u8` | required | SystemVerilog/Verilog source files |
| `target` | `ResolvedTarget` | required | Build target |
| `optimize` | `OptimizeMode` | `.Debug` | Optimization level |
| `trace` | `bool` | `false` | Enable waveform trace output |
| `trace_format` | `TraceFormat` | `.vcd` | Trace format: `.vcd` (human-readable) or `.fst` (compact, requires GTKWave) |
| `verilator_flags` | `[]const []const u8` | `&.{}` | Extra flags passed to verilator (e.g. `-Wall`) |
| `top_module` | `?[]const u8` | `null` | Top module name (defaults to `name`) |
| `clock` | `?[]const u8` | `"clk"` | Clock signal name for `tick()`. Set to `null` for combinational modules |

### `Model` methods

| Method | Description |
|---|---|
| `init(opts) !Model` | Create and initialize the Verilator model. Pass `.trace_file = "out.vcd"` to enable tracing |
| `deinit(*Model)` | Finalize and destroy the model |
| `eval(*Model)` | Evaluate combinational logic (calls Verilator's `eval()`) |
| `tick(*Model)` | Toggle clock high/low with eval (only available when a clock signal is detected) |
| `get(*Model, signal) u64` | Read a signal value |
| `set(*Model, signal, value)` | Write a signal value |
| `getWide(*Model, signal) [*]const u32` | Read a wide (>64-bit) signal |
| `setWide(*Model, signal, [*]const u32)` | Write a wide (>64-bit) signal |
| `gotFinish(*Model) bool` | Returns true when `$finish` is called in the HDL |
| `time(*Model) u64` | Get current simulation time (from `VerilatedContext`) |
| `timeInc(*Model, u64)` | Increment simulation time |

Signals are accessed via a comptime `Signal` enum generated from the Verilator header. Typos in signal names are caught at compile time.

### Signal type mapping

All four signal families are supported: `VL_IN*` (inputs), `VL_OUT*` (outputs), `VL_INOUT*` (bidirectional), and `VL_SIG*` (internal signals via `/*verilator public*/`).

| Macro Suffix | Bit Width | Zig Type |
|---|---|---|
| `*8` | 1-8 | `u8` |
| `*16` | 9-16 | `u16` |
| (none) | 17-32 | `u32` |
| `*64` | 33-64 | `u64` |
| `*W` | 65+ | `[*]u32` (use `getWide`/`setWide`) |

## Clocked modules

For modules with a clock signal, `tick()` is auto-generated:

```zig
const counter = @import("counter");

test "counter counts" {
    var dut = try counter.Model.init(.{});
    defer dut.deinit();

    dut.set(.rst, 1);
    dut.tick();

    dut.set(.rst, 0);
    dut.set(.en, 1);
    dut.tick();
    try std.testing.expectEqual(@as(u64, 1), dut.get(.count));

    dut.tick();
    try std.testing.expectEqual(@as(u64, 2), dut.get(.count));
}
```

The clock signal defaults to `clk`. If your module uses a different name:

```zig
const mod = verilator.addModel(b, .{
    .name = "cpu",
    .sources = &.{"rtl/cpu.sv"},
    .target = target,
    .clock = "sys_clk",  // or null for combinational-only modules
});
```

## Waveform tracing

```zig
var dut = try alu.Model.init(.{ .trace_file = "trace.vcd" });
defer dut.deinit();

// All eval() and tick() calls are automatically dumped to the trace file.
```

Requires `.trace = true` in `addModel` options. Use `.trace_format = .fst` for compact FST files (viewable with GTKWave).

## Known issues

### `.sframe` linker error on Arch/CachyOS (GCC 15+)

On rolling-release Linux distros with GCC 15+ (Arch, CachyOS, etc.), Zig 0.15's self-hosted linker (`zig ld`) fails with:

```
error: fatal linker error: unhandled relocation type 41 (R_X86_64_PC64) in .sframe
```

**Why this happens:** GCC 15 emits `.sframe` sections (a compact stack unwinding format) in the system's `crt1.o` / `crti.o` objects. Zig 0.14 used LLVM's LLD linker which handles these, but Zig 0.15 switched to a self-hosted linker that doesn't support `.sframe` yet.

**Workaround:** Pin the target to a specific glibc version. This makes Zig use its own bundled crt objects (which don't contain `.sframe` sections) instead of the system's:

```sh
zig build test -Dtarget=x86_64-linux-gnu.2.38
```

**If you're consuming zig-verilator as a dependency**, you need to apply this workaround in your own project too — pass `-Dtarget=x86_64-linux-gnu.2.38` when building, or add it to your task runner:

```toml
# mise.toml
[tasks.test]
run = "zig build test -Dtarget=x86_64-linux-gnu.2.38"
```

The glibc 2.38 pin doesn't affect portability — binaries will run on any Linux with glibc 2.38+ (Ubuntu 24.04, Fedora 39, Debian 13, etc.). This workaround is only needed on distros where the system crt objects were built with GCC 15+. It is not needed on macOS, musl-based distros, or distros still using GCC 14 or earlier.

Tracked upstream: [zig#31272](https://codeberg.org/zig/zig/issues/31272).

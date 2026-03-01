# zig-verilator: A Zig Wrapper Library for Verilator HDL Simulation

> **Location:** `~/source/fpga/zig-verilator/`
> **Status:** Design document / planning phase

---

## Problem Statement

[Verilator](https://www.veripool.org/verilator/) is the dominant open-source Verilog/SystemVerilog simulator. It compiles HDL into C++ classes that users drive from C++ testbenches. Every Verilator user writes essentially the same boilerplate:

- Instantiate the generated model class
- Manually toggle `clk`, call `eval()`, dump VCD traces
- Write assertion/check helpers with `printf`
- Manage object lifetimes with raw `new`/`delete`

This works, but the C++ testbench code is tedious, error-prone, and lacks modern ergonomics. There is no existing library that provides a modern-language alternative with first-class Verilator integration.

**zig-verilator** would be the first library to bridge Zig and Verilator, offering a clean, type-safe testbench API powered by Zig's `comptime` metaprogramming and `build.zig` integration.

---

## Why Zig Over C++ for Testbenches

### 1. Comptime Metaprogramming Replaces Boilerplate

C++ Verilator testbenches require a template wrapper class and manual signal access:

```cpp
// C++: testbench.h — 126 lines of template boilerplate
template <typename DUT>
class Testbench {
    DUT* dut;
    VerilatedVcdC* m_trace;
    uint64_t m_tickcount;
    // ... constructor, destructor, tick(), reset(), check(), done() ...
};

// Usage
Testbench<Valu> tb("alu.vcd", argc, argv);
tb.dut->op = OP_ADD;
tb.dut->a = 0xFF;
tb.dut->eval();
assert(tb.dut->result == 0x00);
```

Zig's `comptime` can introspect struct fields and auto-generate typed accessors at compile time — zero runtime cost, zero codegen scripts:

```zig
// Zig: what the user writes
const dut = try verilator.init("alu");
defer dut.deinit();

dut.set(.op, OP_ADD);
dut.set(.a, 0xFF);
dut.eval();
try std.testing.expectEqual(@as(u8, 0x00), dut.get(.result));
```

### 2. Built-in Test Runner

C++ testbenches are standalone `main()` executables with ad-hoc pass/fail tracking:

```cpp
// C++: every testbench reinvents assertion tracking
int total_pass = 0, total_fail = 0;

if (dut->result == expected) {
    total_pass++;
} else {
    total_fail++;
    printf("  FAIL: result got 0x%02X, expected 0x%02X\n",
           dut->result, expected);
}

// ... 400+ lines later ...
printf("\n--- Results: %d passed, %d failed ---\n", total_pass, total_fail);
return total_fail > 0 ? 1 : 0;
```

Zig has a built-in test runner with structured output, filtering, and proper error traces:

```zig
// Zig: tests are first-class
test "ADD 0xFF + 0x01 wraps to zero" {
    const dut = try verilator.init("alu");
    defer dut.deinit();

    dut.set(.op, OP_ADD);
    dut.set(.a, 0xFF);
    dut.set(.b, 0x01);
    dut.eval();

    try std.testing.expectEqual(@as(u8, 0x00), dut.get(.result));
    try std.testing.expectEqual(@as(u4, 0b1011), dut.get(.flags_out)); // Z|H|C
}
```

Run with `zig build test --filter "ADD"` — get structured output, stack traces on failure, no manual bookkeeping.

### 3. Memory Safety Without Runtime Cost

C++ testbenches use raw `new`/`delete` with no protection:

```cpp
// C++: manual lifetime management
DUT* dut = new DUT;
// ... 500 lines of test code ...
// If you forget this, or an early return skips it: memory leak
delete dut;
```

Zig uses `defer` for deterministic cleanup:

```zig
// Zig: impossible to leak
var dut = try verilator.init("cpu");
defer dut.deinit();
// deinit runs no matter how the scope exits
```

### 4. Table-Driven Tests with Comptime Validation

C++ test vectors are runtime arrays with no compile-time validation:

```cpp
// C++: struct array, sizes computed with sizeof tricks
struct TestVec {
    const char* name;
    uint8_t op, a, b, bit_sel, flags_in, exp_result, exp_flags;
};

TestVec tests[] = {
    {"0+0",   OP_ADD, 0x00, 0x00, 0, 0, 0x00, F_Z},
    {"1+1",   OP_ADD, 0x01, 0x01, 0, 0, 0x02, 0},
    // typo in exp_flags? You won't know until runtime
};
int f = run_tests(dut, tests, sizeof(tests)/sizeof(tests[0]), "ADD");
```

Zig validates at compile time and iterates cleanly:

```zig
// Zig: comptime-checked, no sizeof tricks
const add_tests = [_]TestVec{
    .{ .name = "0+0",   .op = .ADD, .a = 0x00, .b = 0x00, .exp_result = 0x00, .exp_flags = .{ .z = true } },
    .{ .name = "1+1",   .op = .ADD, .a = 0x01, .b = 0x01, .exp_result = 0x02, .exp_flags = .{} },
};

for (add_tests) |t| {
    dut.set(.op, @intFromEnum(t.op));
    dut.set(.a, t.a);
    dut.set(.b, t.b);
    dut.eval();
    try std.testing.expectEqual(t.exp_result, dut.get(.result));
}
```

### 5. Simpler Sequential Testbenches

C++ sequential tests (clocked modules) require manual clock management:

```cpp
// C++: 33 lines for CPU simulation loop (from tb_cpu.cpp)
static uint8_t memory[65536];

static int run_until_halt(Testbench<Vcpu>& tb, int max_cycles = 1000) {
    int cycles = 0;
    while (cycles < max_cycles && !tb.dut->halted) {
        tb.dut->mem_rdata = memory[tb.dut->mem_addr];
        tb.dut->eval();
        if (tb.dut->mem_wr) {
            memory[tb.dut->mem_addr] = tb.dut->mem_wdata;
        }
        tb.tick();
        tb.dut->mem_rdata = memory[tb.dut->mem_addr];
        tb.dut->eval();
        cycles++;
    }
    return cycles;
}
```

Zig equivalent with the library handling clock/eval:

```zig
// Zig: same logic, cleaner syntax
var memory = [_]u8{0} ** 65536;

fn runUntilHalt(tb: *Testbench, max_cycles: usize) usize {
    var cycles: usize = 0;
    while (cycles < max_cycles and tb.get(.halted) == 0) : (cycles += 1) {
        tb.set(.mem_rdata, memory[tb.get(.mem_addr)]);
        tb.eval();
        if (tb.get(.mem_wr) != 0) {
            memory[tb.get(.mem_addr)] = tb.get(.mem_wdata);
        }
        tb.tick();
        tb.set(.mem_rdata, memory[tb.get(.mem_addr)]);
        tb.eval();
    }
    return cycles;
}
```

---

## The Hard Part: Bridging Zig and Verilator's C++

### The Core Problem

Verilator generates **C++ classes**, not C. Zig's `@cImport` only works with C headers. The generated model looks like:

```cpp
// Verilator-generated: Valu.h
class alignas(VL_CACHE_LINE_BYTES) Valu VL_NOT_FINAL : public VerilatedModel {
  public:
    // Signals are VL_IN8/VL_OUT8 macros that expand to CData (uint8_t) references
    VL_IN8(&a,7,0);        // input  [7:0] a
    VL_IN8(&b,7,0);        // input  [7:0] b
    VL_OUT8(&result,7,0);  // output [7:0] result

    void eval();
    void trace(VerilatedTraceBaseC* tfp, int levels, int options = 0);
    // ... constructor, destructor, base class methods ...
};
```

Zig cannot:
- Parse C++ class definitions
- Call C++ member functions (implicit `this` pointer)
- Construct/destruct C++ objects
- Access C++ virtual methods or vtables

### The Solution: Auto-Generated C Shim

The library's key contribution is a **build-time shim generator** that:

1. Parses Verilator-generated `V*.h` headers for `VL_IN*`/`VL_OUT*` signal macros
2. Emits an `extern "C"` wrapper with typed getters/setters for every signal
3. Compiles the shim + Verilator C++ output via Zig's build system
4. Exposes a clean Zig API using `comptime` to generate the typed interface

#### What the shim looks like (auto-generated):

```cpp
// GENERATED: valu_shim.cpp
#include "Valu.h"
#include <verilated.h>

extern "C" {

// Lifecycle
void* valu_new(void) {
    Verilated::traceEverOn(true);
    return new Valu;
}

void valu_delete(void* model) {
    delete static_cast<Valu*>(model);
}

void valu_eval(void* model) {
    static_cast<Valu*>(model)->eval();
}

// Signal getters (one per output/input)
uint8_t valu_get_a(void* model)        { return static_cast<Valu*>(model)->a; }
uint8_t valu_get_result(void* model)   { return static_cast<Valu*>(model)->result; }
uint8_t valu_get_flags_out(void* model){ return static_cast<Valu*>(model)->flags_out; }

// Signal setters (one per input)
void valu_set_a(void* model, uint8_t v)       { static_cast<Valu*>(model)->a = v; }
void valu_set_op(void* model, uint8_t v)      { static_cast<Valu*>(model)->op = v; }
void valu_set_flags_in(void* model, uint8_t v){ static_cast<Valu*>(model)->flags_in = v; }

// VCD tracing
void* valu_trace_new(void)                { return new VerilatedVcdC; }
void  valu_trace_open(void* t, const char* f) { static_cast<VerilatedVcdC*>(t)->open(f); }
void  valu_trace_dump(void* t, uint64_t time) { static_cast<VerilatedVcdC*>(t)->dump(time); }
void  valu_trace_close(void* t)           { static_cast<VerilatedVcdC*>(t)->close(); delete static_cast<VerilatedVcdC*>(t); }
void  valu_trace_register(void* model, void* t) {
    static_cast<Valu*>(model)->trace(static_cast<VerilatedVcdC*>(t), 99);
}

} // extern "C"
```

#### How the shim generator works:

The generator parses Verilator headers by scanning for the signal macro patterns:

```
VL_IN8(&name,high,low)    → CData  (uint8_t)   input
VL_IN16(&name,high,low)   → SData  (uint16_t)  input
VL_IN(&name,high,low)     → IData  (uint32_t)  input
VL_IN64(&name,high,low)   → QData  (uint64_t)  input
VL_INW(&name,high,low,words) → WData (uint32_t[]) wide input
VL_OUT* variants           → same types, outputs
```

These macros are stable across Verilator versions and are the documented public API. The generator is straightforward regex/string parsing — no need for a full C++ parser.

### Zig-Side API Design

The Zig side wraps the C shim functions into a type-safe generic struct:

```zig
// src/verilator.zig — the library's public API

pub fn Model(comptime signal_desc: []const SignalDesc) type {
    return struct {
        const Self = @This();

        handle: *anyopaque,
        trace_handle: ?*anyopaque = null,
        tick_count: u64 = 0,

        // comptime-generated enum of signal names
        pub const Signal = blk: {
            // Build enum from signal_desc at comptime
            // ...
        };

        pub fn init() !Self { ... }
        pub fn deinit(self: *Self) void { ... }

        pub fn eval(self: *Self) void {
            self.c_eval_fn(self.handle);
        }

        pub fn tick(self: *Self) void {
            self.set(.clk, 1);
            self.eval();
            if (self.trace_handle) |t| self.c_trace_dump(t, self.tick_count * 10 + 5);
            self.set(.clk, 0);
            self.eval();
            if (self.trace_handle) |t| self.c_trace_dump(t, self.tick_count * 10 + 10);
            self.tick_count += 1;
        }

        pub fn get(self: *Self, comptime signal: Signal) ... { ... }
        pub fn set(self: *Self, comptime signal: Signal, value: ...) void { ... }
    };
}
```

### Build System Integration

The key user-facing piece — `build.zig` step that runs Verilator + generates shim + compiles everything:

```zig
// User's build.zig
const std = @import("std");
const verilator = @import("zig-verilator");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});

    // This single call:
    // 1. Runs `verilator --cc` on the .sv files
    // 2. Parses the generated V*.h header
    // 3. Auto-generates the C shim
    // 4. Compiles Verilator C++ output + shim with system C++ compiler
    // 5. Returns a module the test can @import
    const alu = verilator.addModel(b, .{
        .name = "alu",
        .sources = &.{ "rtl/alu.sv" },
        .target = target,
        .trace = true,  // enable VCD
    });

    const tests = b.addTest(.{
        .root_source_file = b.path("test/tb_alu.zig"),
        .target = target,
    });
    tests.root_module.addImport("alu", alu);

    const run_tests = b.addRunArtifact(tests);
    b.step("test", "Run testbenches").dependOn(&run_tests.step);
}
```

---

## Architecture

```
zig-verilator/
├── build.zig              # Library's own build
├── build.zig.zon          # Package manifest
├── src/
│   ├── verilator.zig      # Public API: Model generic, tick/eval/trace
│   ├── shim_gen.zig       # Parses V*.h headers, emits C shim .cpp
│   ├── build_step.zig     # Custom build step: verilator → shim → compile
│   └── c_api.zig          # @cImport of generated shim + extern fn decls
├── templates/
│   └── shim.cpp.template  # Template for the generated C++ shim
├── test/
│   ├── fixtures/           # Small .sv files for testing the library itself
│   │   ├── counter.sv
│   │   └── alu.sv
│   └── test_model.zig     # Tests for the zig-verilator library
└── examples/
    └── blinky/            # Minimal example project
        ├── build.zig
        ├── rtl/blinky.sv
        └── test/tb_blinky.zig
```

### Key Components

1. **`shim_gen.zig`** — Parses `VL_IN*/VL_OUT*` macros from Verilator-generated headers. Emits a `.cpp` file with `extern "C"` getters/setters/lifecycle functions. This is the core contribution.

2. **`build_step.zig`** — Custom `std.Build.Step` that orchestrates: run Verilator CLI → parse output header → generate shim → compile C++ objects → produce a Zig module. Handles `-CFLAGS`, trace options, Verilator warnings.

3. **`verilator.zig`** — The user-facing API. `Model` comptime-generic struct with `eval()`, `tick()`, `reset()`, `get()`/`set()` for signals, VCD trace management.

4. **`c_api.zig`** — Low-level `extern fn` declarations that map to the generated shim functions. Used internally by `verilator.zig`.

---

## Signal Type Mapping

| Verilator Macro | C++ Type | Width | Zig Type |
|---|---|---|---|
| `VL_IN8` / `VL_OUT8` | `CData` (uint8_t) | 1-8 bits | `u8` |
| `VL_IN16` / `VL_OUT16` | `SData` (uint16_t) | 9-16 bits | `u16` |
| `VL_IN` / `VL_OUT` | `IData` (uint32_t) | 17-32 bits | `u32` |
| `VL_IN64` / `VL_OUT64` | `QData` (uint64_t) | 33-64 bits | `u64` |
| `VL_INW` / `VL_OUTW` | `WData[]` (uint32_t[]) | 65+ bits | `[]u32` |

The shim generator reads the macro name to determine the C type and generates appropriately-typed getter/setter functions.

---

## Implementation Phases

### Phase 1: Minimal Proof-of-Concept
- Manual C shim for a single combinational module (ALU)
- Zig test that calls through the shim
- `build.zig` that compiles Verilator output + shim + Zig test
- Validates the fundamental approach works end-to-end

### Phase 2: Shim Generator
- `shim_gen.zig` — parse `V*.h` for signal macros, emit `.cpp`
- Handle all signal types (VL_IN8 through VL_INW)
- Handle modules with `clk`/`rst` signals (detect sequential vs combinational)
- Test with multiple module types from the GB project

### Phase 3: Build Step Integration
- `build_step.zig` — custom build step that runs Verilator + shim_gen
- Auto-detect Verilator installation
- Pass through Verilator flags (-Wall, -Wno-*, --trace, etc.)
- Compile Verilator C++ output + shim using Zig's C++ compilation

### Phase 4: Ergonomic Zig API
- `Model` comptime generic with typed `.get()`/`.set()`
- `tick()`, `reset()`, `eval()` lifecycle methods
- VCD trace support (open, dump, close)
- Integration with `std.testing` for assertions

### Phase 5: Polish and Packaging
- `build.zig.zon` for Zig package manager
- Documentation and examples
- CI with a few example designs
- README with before/after comparisons

---

## Side-by-Side: Complete ALU Testbench

### C++ (current — 451 lines, `sim/tb/tb_alu.cpp`)

```cpp
#include "Valu.h"
#include <verilated.h>
#include <cstdint>
#include <cstdio>

enum AluOp : uint8_t {
    OP_ADD  = 0b00'000,
    OP_ADC  = 0b00'001,
    // ... 22 more entries
};

#define F_Z (1 << 3)
#define F_N (1 << 2)
#define F_H (1 << 1)
#define F_C (1 << 0)

struct TestVec {
    const char* name;
    uint8_t op, a, b, bit_sel, flags_in, exp_result, exp_flags;
};

static int run_tests(Valu* dut, const TestVec* tests, int count, const char* group) {
    int pass = 0, fail = 0;
    for (int i = 0; i < count; i++) {
        const auto& t = tests[i];
        dut->op       = t.op;
        dut->a        = t.a;
        dut->b        = t.b;
        dut->bit_sel  = t.bit_sel;
        dut->flags_in = t.flags_in;
        dut->eval();
        bool result_ok = (dut->result == t.exp_result);
        bool flags_ok  = (dut->flags_out == t.exp_flags);
        if (result_ok && flags_ok) { pass++; }
        else {
            fail++;
            printf("  FAIL [%s] %s: a=0x%02X b=0x%02X\n", group, t.name, t.a, t.b);
        }
    }
    return fail;
}

int main(int argc, char** argv) {
    Verilated::commandArgs(argc, argv);
    Valu* dut = new Valu;
    int total_pass = 0, total_fail = 0;

    TestVec add_tests[] = {
        {"0+0", OP_ADD, 0x00, 0x00, 0, 0, 0x00, F_Z},
        {"1+1", OP_ADD, 0x01, 0x01, 0, 0, 0x02, 0},
        // ... many more
    };
    total_fail += run_tests(dut, add_tests, sizeof(add_tests)/sizeof(add_tests[0]), "ADD");

    // ... repeat for 11 more test groups ...

    printf("\n--- Results: %d passed, %d failed ---\n", total_pass, total_fail);
    delete dut;
    return total_fail > 0 ? 1 : 0;
}
```

### Zig (with zig-verilator — estimated ~200 lines)

```zig
const std = @import("std");
const alu = @import("alu"); // auto-generated from build.zig

const AluOp = enum(u5) {
    ADD  = 0b00_000,
    ADC  = 0b00_001,
    // ...
};

const Flags = packed struct(u4) { c: bool = false, h: bool = false, n: bool = false, z: bool = false };

const TestVec = struct {
    name: []const u8,
    op: u5,
    a: u8,
    b: u8 = 0,
    bit_sel: u3 = 0,
    flags_in: u4 = 0,
    exp_result: u8,
    exp_flags: u4,
};

fn runTests(dut: *alu.Model, tests: []const TestVec) !void {
    for (tests) |t| {
        dut.set(.op, t.op);
        dut.set(.a, t.a);
        dut.set(.b, t.b);
        dut.set(.bit_sel, t.bit_sel);
        dut.set(.flags_in, t.flags_in);
        dut.eval();

        const result = dut.get(.result);
        const flags = dut.get(.flags_out);
        if (result != t.exp_result or flags != t.exp_flags) {
            std.debug.print("FAIL [{s}]: got result=0x{x:0>2} flags=0x{x}, expected 0x{x:0>2} 0x{x}\n",
                .{ t.name, result, flags, t.exp_result, t.exp_flags });
            return error.TestFailed;
        }
    }
}

test "ADD operations" {
    var dut = try alu.Model.init(.{});
    defer dut.deinit();

    try runTests(&dut, &.{
        .{ .name = "0+0",       .op = 0b00_000, .a = 0x00, .b = 0x00, .exp_result = 0x00, .exp_flags = 0b1000 },
        .{ .name = "1+1",       .op = 0b00_000, .a = 0x01, .b = 0x01, .exp_result = 0x02, .exp_flags = 0b0000 },
        .{ .name = "0xFF+0x01", .op = 0b00_000, .a = 0xFF, .b = 0x01, .exp_result = 0x00, .exp_flags = 0b1011 },
    });
}

test "SUB operations" {
    var dut = try alu.Model.init(.{});
    defer dut.deinit();

    try runTests(&dut, &.{
        .{ .name = "0-0", .op = 0b00_010, .a = 0x00, .b = 0x00, .exp_result = 0x00, .exp_flags = 0b1100 },
        // ...
    });
}
```

Run: `zig build test` or `zig build test --filter "ADD"`

---

## Verification Plan

1. **Unit test the shim generator** — feed it known `V*.h` content, assert correct `.cpp` output
2. **End-to-end with simple combinational module** — counter.sv or alu.sv through full pipeline
3. **End-to-end with clocked module** — verify `tick()`, `reset()`, VCD output
4. **Compare outputs** — run same test vectors in C++ and Zig, results must match
5. **Test with the GB project modules** — port one real testbench (ALU recommended) as validation

---

## Dependencies and Prerequisites

- **Zig 0.14+** (latest stable; for `std.Build` API)
- **Verilator 5.x** (installed on PATH; the library invokes it as a subprocess)
- **System C++ compiler** (g++ or clang++; Zig's build system can drive it)
- No other dependencies — Zig + Verilator + C++ compiler, all of which Verilator users already have

# TODO

Features not yet implemented. Roughly in priority order.

## randReset configuration

Expose `VerilatedContext::randReset(val)` to control initial signal values:
- 0 = all zeros (current default)
- 1 = all ones
- 2 = random

Add as an option in `Model.Options` and call on the context before first eval.

## Coverage support

When compiled with `--coverage`, Verilator instruments the model for line/toggle/user coverage.

- Add `coverage: bool = false` to `AddModelOptions`
- Pass `--coverage` to Verilator when enabled
- Link `verilated_cov.cpp`
- Generate `writeCoverage(filename)` shim wrapping `VerilatedCovContext::write()`
- Expose in Zig as `model.writeCoverage("coverage.dat")`

## DPI source compilation

Support user-provided C/C++ DPI import functions.

- Add `dpi_sources: []const []const u8 = &.{}` to `AddModelOptions`
- Append these files to `cpp_sources` in the build step
- No shim changes needed — Verilator links DPI functions automatically

## eval_step / eval_end_step

For multi-model simulations sharing a `VerilatedContext`, Verilator requires split evaluation:

```cpp
model1->eval_step();
model2->eval_step();
model1->eval_end_step();
model2->eval_end_step();
```

- Generate `evalStep()` and `evalEndStep()` shim functions
- Expose on the Zig `Model` struct

## Trace time unit / precision

Expose `set_time_unit()` and `set_time_resolution()` on the trace object so users can control the timescale in VCD/FST output.

## Save / restore (simulation checkpointing)

Verilator supports `--savable` for saving and restoring simulation state via `VerilatedSave` / `VerilatedRestore`. Useful for long simulations or snapshot testing.

## VPI (Verilog Procedural Interface)

Verilator supports a limited VPI subset via `verilated_vpi.h` for runtime signal inspection. Much slower than direct access but allows dynamic signal lookup by name. Low priority since our comptime API covers the common case.

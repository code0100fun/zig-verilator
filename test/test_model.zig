const std = @import("std");
const alu = @import("alu");
const counter = @import("counter");

// ============================================================================
// ALU tests (combinational)
// ============================================================================

test "ALU ADD" {
    var dut = try alu.Model.init(.{});
    defer dut.deinit();

    dut.set(.op, 0); // ADD
    dut.set(.a, 0x10);
    dut.set(.b, 0x20);
    dut.eval();
    try std.testing.expectEqual(@as(u64, 0x30), dut.get(.result));
    try std.testing.expectEqual(@as(u64, 0), dut.get(.zero));
}

test "ALU ADD zero result" {
    var dut = try alu.Model.init(.{});
    defer dut.deinit();

    dut.set(.op, 0); // ADD
    dut.set(.a, 0x00);
    dut.set(.b, 0x00);
    dut.eval();
    try std.testing.expectEqual(@as(u64, 0x00), dut.get(.result));
    try std.testing.expectEqual(@as(u64, 1), dut.get(.zero));
}

test "ALU SUB" {
    var dut = try alu.Model.init(.{});
    defer dut.deinit();

    dut.set(.op, 1); // SUB
    dut.set(.a, 0x30);
    dut.set(.b, 0x10);
    dut.eval();
    try std.testing.expectEqual(@as(u64, 0x20), dut.get(.result));
}

test "ALU AND" {
    var dut = try alu.Model.init(.{});
    defer dut.deinit();

    dut.set(.op, 2); // AND
    dut.set(.a, 0xFF);
    dut.set(.b, 0x0F);
    dut.eval();
    try std.testing.expectEqual(@as(u64, 0x0F), dut.get(.result));
}

test "ALU OR" {
    var dut = try alu.Model.init(.{});
    defer dut.deinit();

    dut.set(.op, 3); // OR
    dut.set(.a, 0xF0);
    dut.set(.b, 0x0F);
    dut.eval();
    try std.testing.expectEqual(@as(u64, 0xFF), dut.get(.result));
}

test "ALU XOR" {
    var dut = try alu.Model.init(.{});
    defer dut.deinit();

    dut.set(.op, 4); // XOR
    dut.set(.a, 0xFF);
    dut.set(.b, 0xFF);
    dut.eval();
    try std.testing.expectEqual(@as(u64, 0x00), dut.get(.result));
    try std.testing.expectEqual(@as(u64, 1), dut.get(.zero));
}

test "ALU ADD overflow wraps" {
    var dut = try alu.Model.init(.{});
    defer dut.deinit();

    dut.set(.op, 0); // ADD
    dut.set(.a, 0xFF);
    dut.set(.b, 0x01);
    dut.eval();
    try std.testing.expectEqual(@as(u64, 0x00), dut.get(.result));
    try std.testing.expectEqual(@as(u64, 1), dut.get(.zero));
}

// ============================================================================
// Counter tests (clocked)
// ============================================================================

test "counter reset" {
    var dut = try counter.Model.init(.{});
    defer dut.deinit();

    // Assert reset
    dut.set(.rst, 1);
    dut.set(.en, 0);
    dut.tick();
    try std.testing.expectEqual(@as(u64, 0), dut.get(.count));
}

test "counter counts when enabled" {
    var dut = try counter.Model.init(.{});
    defer dut.deinit();

    // Reset first
    dut.set(.rst, 1);
    dut.set(.en, 0);
    dut.tick();

    // Enable counting
    dut.set(.rst, 0);
    dut.set(.en, 1);

    dut.tick();
    try std.testing.expectEqual(@as(u64, 1), dut.get(.count));

    dut.tick();
    try std.testing.expectEqual(@as(u64, 2), dut.get(.count));

    dut.tick();
    try std.testing.expectEqual(@as(u64, 3), dut.get(.count));
}

test "counter holds when disabled" {
    var dut = try counter.Model.init(.{});
    defer dut.deinit();

    // Reset
    dut.set(.rst, 1);
    dut.set(.en, 0);
    dut.tick();

    // Count to 5
    dut.set(.rst, 0);
    dut.set(.en, 1);
    for (0..5) |_| dut.tick();
    try std.testing.expectEqual(@as(u64, 5), dut.get(.count));

    // Disable — should hold at 5
    dut.set(.en, 0);
    dut.tick();
    try std.testing.expectEqual(@as(u64, 5), dut.get(.count));
    dut.tick();
    try std.testing.expectEqual(@as(u64, 5), dut.get(.count));
}

test "counter wraps at 255" {
    var dut = try counter.Model.init(.{});
    defer dut.deinit();

    dut.set(.rst, 1);
    dut.set(.en, 0);
    dut.tick();

    dut.set(.rst, 0);
    dut.set(.en, 1);
    for (0..256) |_| dut.tick();
    try std.testing.expectEqual(@as(u64, 0), dut.get(.count));
}

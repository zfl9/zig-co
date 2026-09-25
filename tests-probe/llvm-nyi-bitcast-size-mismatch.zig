// Expected: REJECT -- Sema refuses the bitcast between types of different size.
//
// This pins the last link of the chain: a value-bearing vector cannot be bitcast into the one
// non-by-ref array shape, so the zero-length array stays out of reach of a runtime operand.
// The array stays inside the body on purpose, so the rejection comes from the bitcast size
// rule rather than from the ABI check on an array return slot.
export fn size_mismatch(value: @Vector(4, u8)) u8 {
    const empty: [0]u8 = @bitCast(value);
    return empty.len;
}

pub fn main() !void {
    std.mem.doNotOptimizeAway(size_mismatch(@splat(1)));
}

const std = @import("std");

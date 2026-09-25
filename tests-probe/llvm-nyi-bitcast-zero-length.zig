// Expected: PASS -- the only array shape that is not by-ref, and why it still misses both sites.
//
// isByRef answers hasRuntimeBits for arrays, so a zero-length array is the single non-by-ref
// array type. A zero-length type carries no runtime bits, so its value is a constant and Sema
// folds the bitcast away: AIR shows ret_safe(<@Vector(0, u8), .{}), with no bitcast instruction
// at all. Together with the size-mismatch probe this closes the search.
export fn zero_length_roundtrip(value: @Vector(0, u8)) @Vector(0, u8) {
    const out: @Vector(0, u8) = @bitCast(@as([0]u8, @bitCast(value)));
    return out;
}

pub fn main() void {
    std.mem.doNotOptimizeAway(zero_length_roundtrip(undefined));
}

const std = @import("std");

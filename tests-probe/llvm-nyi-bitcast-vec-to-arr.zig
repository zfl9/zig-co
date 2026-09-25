// Expected: PASS -- a vector bitcast into an array that is consumed in place.
//
// The AIR carries exactly one bitcast ([4]u8 <- @Vector(4, u8)), yet the vector-to-non-ref-array
// site is not reached: isByRef reports an array with runtime bits as by-ref, so the result side
// takes the by-ref path. This is the evidence for calling that site unreachable from Zig source.
export fn consumed(value: @Vector(4, u8)) u8 {
    const bytes: [4]u8 = @bitCast(value);
    return bytes[0] +% bytes[1];
}

pub fn main() !void {
    if (consumed(.{ 1, 2, 3, 4 }) != 3) return error.SnapshotViolation;
}

const std = @import("std");

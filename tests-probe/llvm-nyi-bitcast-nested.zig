// Expected: PASS -- a nested bitcast whose inner result feeds the outer one.
//
// AIR carries both directions, array <- vector and then vector <- array, and neither site fires:
// a local array is a memory location, so the source is by-ref on the way back. Nested because
// that is the only way to hand the backend a non-ref array value at all. The result stays a
// vector because an array return slot is rejected by the ABI check before any bitcast runs.
export fn nested(value: @Vector(4, u8)) @Vector(4, u8) {
    const out: @Vector(4, u8) = @bitCast(@as([4]u8, @bitCast(value)));
    return out;
}

pub fn main() !void {
    const got = std.mem.asBytes(&nested(.{ 1, 2, 3, 4 }));
    if (!std.mem.eql(u8, got, &.{ 1, 2, 3, 4 })) return error.SnapshotViolation;
}

const std = @import("std");

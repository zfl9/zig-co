// The protocol is a namespace lookup plus an ordinary call: a `pub` type and a
// `pub next` are visible to a loop in another file, exactly like any other
// declaration.
// Coverage: cross-file iterator type, `next` reached from the importing file,
// temporary operand owned by the loop.
const std = @import("std");
const assert = std.debug.assert;
const counter = @import("lib/counter.zig");

fn makeCounter(end: u32) counter.Counter {
    return .{ .end = end };
}

pub fn main() void {
    var sum: u32 = 0;
    for (makeCounter(4)) |value| sum += value;
    assert(sum == 0 + 1 + 2 + 3);

    var named = makeCounter(3);
    var borrowed: u32 = 0;
    for (&named) |value| borrowed += value;
    assert(borrowed == 0 + 1 + 2);
    assert(named.at == 3);
}

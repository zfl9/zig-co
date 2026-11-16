// The protocol is a namespace lookup plus an ordinary call: a `pub` type and a
// `pub next` are visible to a loop in another file, exactly like any other
// declaration.
// Coverage: cross-file iterator type, `next` reached from the importing file,
// temporary operand owned by the loop.
const check = @import("lib/check.zig").check;
const counter = @import("lib/counter.zig");

fn makeCounter(end: u32) counter.Counter {
    return .{ .end = end };
}

pub fn main() void {
    var sum: u32 = 0;
    for (makeCounter(4)) |value| sum += value;
    check(sum == 0 + 1 + 2 + 3, @src());

    var named = makeCounter(3);
    var borrowed: u32 = 0;
    for (&named) |value| borrowed += value;
    check(borrowed == 0 + 1 + 2, @src());
    check(named.at == 3, @src());
}

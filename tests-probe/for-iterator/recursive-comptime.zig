// Recursive comptime evaluation analyzes the same ZIR body again while the outer
// loop is still in flight. The loop state is keyed by ZIR index, so each nested
// analysis must get its own state table and restore the outer one.
// Coverage: comptime recursion whose body contains a named iterator borrowed
// with `for (&it)`; per-call results are independent.
const std = @import("std");
const assert = std.debug.assert;

const Counter = struct {
    end: u32,
    at: u32 = 0,

    fn next(self: *Counter) ?u32 {
        if (self.at == self.end) return null;
        const value = self.at;
        self.at += 1;
        return value;
    }
};

fn recurse(comptime depth: u32) u32 {
    var it = Counter{ .end = 3 };
    var total: u32 = 0;
    for (&it) |value| {
        if (depth > 0) total += recurse(depth - 1);
        total += value;
    }
    return total;
}

pub fn main() void {
    comptime {
        // depth 0: 0+1+2 = 3; depth 1: 3*3 + 3 = 12; depth 2: 3*12 + 3 = 39.
        if (recurse(0) != 3) @compileError("comptime depth 0");
        if (recurse(1) != 12) @compileError("comptime depth 1");
        if (recurse(2) != 39) @compileError("comptime depth 2");
    }
    assert(recurse(2) == 39);
}

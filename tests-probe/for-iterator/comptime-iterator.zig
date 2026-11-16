// A normal `for` runs in a comptime context without any unrolling promise:
// `comptime` blocks and ordinary functions evaluated at comptime use the same
// loop lowering as runtime code.
// Coverage: a temporary iterator inside `comptime {}`; a named mutable local
// borrowed with `for (&it)` inside a function evaluated at comptime; the same
// function with a runtime argument, source unchanged; an iterator plus an
// unbounded index range at comptime.
const assert = @import("lib/assert.zig").assert;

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

fn sumTo(end: u32) u32 {
    var it = Counter{ .end = end };
    var total: u32 = 0;
    for (&it) |value| total += value;
    return total;
}

fn sumIndexed(end: u32) u32 {
    var it = Counter{ .end = end };
    var total: u32 = 0;
    for (&it, 0..) |value, index| total += value + @as(u32, @intCast(index));
    return total;
}

pub fn main() void {
    comptime {
        var temporary_total: u32 = 0;
        for (Counter{ .end = 4 }) |value| temporary_total += value;
        if (temporary_total != 0 + 1 + 2 + 3) @compileError("comptime temporary iterator");

        if (sumTo(5) != 0 + 1 + 2 + 3 + 4) @compileError("comptime named iterator");
        if (sumIndexed(3) != (0 + 0) + (1 + 1) + (2 + 2)) @compileError("comptime indexed iterator");
    }

    assert(sumTo(4) == 0 + 1 + 2 + 3, @src());
    assert(sumTo(0) == 0, @src());
    assert(sumIndexed(3) == (0 + 0) + (1 + 1) + (2 + 2), @src());
}

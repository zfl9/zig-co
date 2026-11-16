// A `for` loop drives an iterator through `next(*Self)`: the operand is evaluated
// once, the loop owns a mutable copy of the resulting value, and `next` runs once
// per iteration plus once for the terminating null.
// Coverage: temporary operand, call count N+1, `|_|` still advances, empty
// iterator plus `else`, `break` skips `else` and does not call `next` again.
const check = @import("lib/check.zig").check;

var calls: u32 = 0;

const Counter = struct {
    end: u32,
    at: u32 = 0,

    // Non-pub is enough inside one file; cross-file access is covered by the
    // not-pub rejection case.
    fn next(self: *Counter) ?u32 {
        calls += 1;
        if (self.at == self.end) return null;
        const value = self.at;
        self.at += 1;
        return value;
    }
};

fn makeCounter(end: u32) Counter {
    return .{ .end = end };
}

pub fn main() void {
    var sum: u32 = 0;
    for (makeCounter(5)) |value| sum += value;
    check(sum == 0 + 1 + 2 + 3 + 4, @src());
    check(calls == 6, @src());

    calls = 0;
    var discarded: u32 = 0;
    for (makeCounter(3)) |_| discarded += 1;
    check(discarded == 3, @src());
    check(calls == 4, @src());

    calls = 0;
    var else_ran = false;
    for (makeCounter(0)) |_| {} else else_ran = true;
    check(else_ran, @src());
    check(calls == 1, @src());

    calls = 0;
    var break_ran = false;
    var total: u32 = 0;
    for (makeCounter(10)) |value| {
        total += value;
        if (value == 2) break;
    } else break_ran = true;
    check(total == 0 + 1 + 2, @src());
    check(!break_ran, @src());
    check(calls == 3, @src());

    calls = 0;
    var evens: u32 = 0;
    for (makeCounter(6)) |value| {
        if (value % 2 != 0) continue;
        evens += value;
    }
    check(evens == 0 + 2 + 4, @src());
    check(calls == 7, @src());
}

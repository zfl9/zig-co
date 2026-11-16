// `else` and labels keep the meaning they have for indexable `for` loops:
// `else` runs when the iterator is exhausted normally and is skipped by `break`;
// `continue` calls `next` again, and a labeled `continue` abandons the rest of
// the inner loop for the next outer element.
// Coverage: unlabeled `continue`, labeled `continue`, labeled `break`, `else`
// on normal exhaustion, and a fresh inner iterator per outer iteration.
const check = @import("lib/check.zig").check;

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

fn makeCounter(end: u32) Counter {
    return .{ .end = end };
}

pub fn main() void {
    // A nested iterator that continues every odd value.
    var pairs: u32 = 0;
    for (makeCounter(3)) |x| {
        var inner = makeCounter(3);
        for (&inner) |y| {
            if (y == 1) continue;
            pairs += x * 10 + y;
        }
    }
    check(pairs == 66, @src());

    // Labeled continue abandons the inner loop; labeled break leaves both.
    var outer = makeCounter(4);
    var processed: u32 = 0;
    var outer_else = false;
    outer: for (&outer) |x| {
        var inner = makeCounter(4);
        for (&inner) |y| {
            processed += 1;
            if (x == 1 and y == 0) continue :outer;
            if (x == 2 and y == 1) break :outer;
        }
    } else outer_else = true;
    check(processed == 7, @src());
    check(!outer_else, @src());

    // Normal exhaustion runs else, including for an empty iterator.
    var exhausted = makeCounter(2);
    var else_ran = false;
    for (&exhausted) |_| {} else else_ran = true;
    check(else_ran, @src());

    var empty = makeCounter(0);
    var empty_else = false;
    for (&empty) |_| {} else empty_else = true;
    check(empty_else, @src());

    // `break` carries a value out of the loop expression; `else` provides the
    // value for normal exhaustion.
    var break_value_it = makeCounter(4);
    const break_value = for (&break_value_it) |value| {
        if (value == 2) break value * 10;
    } else 0;
    check(break_value == 20, @src());

    var exhausted_it = makeCounter(2);
    const else_value = for (&exhausted_it) |_| {} else 7;
    check(else_value == 7, @src());
}

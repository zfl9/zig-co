// Explicit borrowing and owned copies are two different things.
// Coverage: `for (&it)` shares a named iterator and a `break` leaves it in place
// for the next loop; `for (p)` borrows through a pointer operand; a `const`
// local, a function parameter, a capture, a field, and an array element are read
// as owned copies and never advance the storage they came from.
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

const FieldHolder = struct {
    it: Counter,
};

fn consume(it: Counter) u32 {
    var total: u32 = 0;
    for (it) |value| total += value;
    return total;
}

fn captureCopy(maybe: ?Counter) u32 {
    if (maybe) |it| {
        var total: u32 = 0;
        for (it) |value| total += value;
        return total;
    }
    return 0;
}

pub fn main() void {
    var it = Counter{ .end = 4 };
    for (&it) |value| {
        if (value == 1) break;
    }
    check(it.at == 2, @src());

    var rest: u32 = 0;
    for (&it) |value| rest += value;
    check(rest == 2 + 3, @src());
    check(it.at == 4, @src());

    var pointed = Counter{ .end = 3 };
    const pointer = &pointed;
    var pointer_sum: u32 = 0;
    for (pointer) |value| pointer_sum += value;
    check(pointer_sum == 0 + 1 + 2, @src());
    check(pointed.at == 3, @src());

    const const_it = Counter{ .end = 3 };
    var copy_sum: u32 = 0;
    for (const_it) |value| copy_sum += value;
    check(copy_sum == 0 + 1 + 2, @src());
    check(const_it.at == 0, @src());

    const holder = FieldHolder{ .it = .{ .end = 2 } };
    var field_sum: u32 = 0;
    for (holder.it) |value| field_sum += value;
    check(field_sum == 0 + 1, @src());
    check(holder.it.at == 0, @src());

    const items = [_]Counter{ .{ .end = 3 }, .{ .end = 1 } };
    var elem_sum: u32 = 0;
    for (items[0]) |value| elem_sum += value;
    check(elem_sum == 0 + 1 + 2, @src());
    check(items[0].at == 0, @src());

    check(consume(.{ .end = 4 }) == 0 + 1 + 2 + 3, @src());
    check(captureCopy(.{ .end = 2 }) == 0 + 1, @src());
    check(captureCopy(null) == 0, @src());
}

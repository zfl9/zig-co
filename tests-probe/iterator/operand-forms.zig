// The operand and the receiver are independent. A value operand is copied into
// the loop's mutable iterator slot; a pointer operand borrows its pointee. Only
// the operand type decides, not the syntax that produced the value.
// Coverage: call, `@as`, `if`, `switch`, block, and bare-local value operands
// against all three receivers; `for (&it)` + `*Self` continuing after a `break`;
// `for (&it)` + `Self` observing a body write on the next call; pointer operands;
// const storage borrowed explicitly.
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

const ByValue = struct {
    value: u32,

    fn next(self: ByValue) ?u32 {
        return self.value;
    }
};

const Live = struct {
    at: u32 = 0,
    end: u32,

    fn next(self: Live) ?u32 {
        if (self.at == self.end) return null;
        return self.at;
    }
};

const ConstView = struct {
    cursor: *u32,
    end: u32,

    fn next(self: *const ConstView) ?u32 {
        if (self.cursor.* == self.end) return null;
        const value = self.cursor.*;
        self.cursor.* += 1;
        return value;
    }
};

fn makeCounter(end: u32) Counter {
    return .{ .end = end };
}

pub fn main() void {
    // A call result has no storage of its own: the loop materializes it into the
    // iterator slot, which gives `next(*Self)` a mutable receiver.
    var call_sum: u32 = 0;
    for (makeCounter(3)) |value| call_sum += value;
    assert(call_sum == 0 + 1 + 2, @src());

    // A bare local is a value operand too: the loop copies it, so `next(*Self)`
    // advances the copy while the named object stays put. Borrowing the same
    // local afterwards starts from the beginning, which proves the first loop
    // consumed only its own copy.
    var stored = Counter{ .end = 3 };
    stored.at += 0;
    var stored_sum: u32 = 0;
    for (stored) |value| stored_sum += value;
    assert(stored_sum == 0 + 1 + 2, @src());
    assert(stored.at == 0, @src());
    var stored_borrow_sum: u32 = 0;
    for (&stored) |value| stored_borrow_sum += value;
    assert(stored_borrow_sum == 0 + 1 + 2, @src());
    assert(stored.at == 3, @src());

    // `@as` is a value expression; `Self` loads a copy on every call.
    var as_calls: u32 = 0;
    for (@as(ByValue, .{ .value = 5 })) |value| {
        assert(value == 5, @src());
        as_calls += 1;
        if (as_calls == 2) break;
    }
    assert(as_calls == 2, @src());

    // An `if` value expression is materialized once, before the first `next`.
    const take_short = true;
    var if_sum: u32 = 0;
    for (if (take_short) makeCounter(2) else makeCounter(9)) |value| if_sum += value;
    assert(if_sum == 0 + 1, @src());

    // A `switch` value expression with a `*const Self` receiver; the external
    // cursor is what advances.
    var cursor: u32 = 0;
    const arm: u32 = 1;
    var switch_sum: u32 = 0;
    for (switch (arm) {
        0 => ConstView{ .cursor = &cursor, .end = 0 },
        else => ConstView{ .cursor = &cursor, .end = 2 },
    }) |value| switch_sum += value;
    assert(switch_sum == 0 + 1, @src());
    assert(cursor == 2, @src());

    // A block value expression with a `Self` receiver.
    var block_calls: u32 = 0;
    for (blk: {
        break :blk ByValue{ .value = 4 };
    }) |value| {
        assert(value == 4, @src());
        block_calls += 1;
        if (block_calls == 1) break;
    }
    assert(block_calls == 1, @src());

    // `for (&it)` + `*Self`: the borrow advances the named storage, and a `break`
    // leaves it where the next loop resumes.
    var it = Counter{ .end = 5 };
    for (&it) |value| {
        if (value == 1) break;
    }
    assert(it.at == 2, @src());
    var rest: u32 = 0;
    for (&it) |value| rest += value;
    assert(rest == 2 + 3 + 4, @src());
    assert(it.at == 5, @src());

    // `for (&it)` + `Self`: every call loads a copy of the borrowed storage, so
    // a write in the body is visible to the next `next`; this is not an entry
    // snapshot. A snapshot would keep reading `at == 0` and never terminate.
    var live = Live{ .at = 0, .end = 3 };
    var live_count: u32 = 0;
    for (&live) |value| {
        assert(value == live.at, @src());
        live_count += 1;
        live.at += 1;
    }
    assert(live_count == 3, @src());
    assert(live.at == 3, @src());

    // A pointer operand is a borrow; `Self` loads a copy of the pointee on each
    // call, so advancing the pointee's own field is what drives the loop.
    var pointed = Counter{ .end = 3 };
    const pointer = &pointed;
    var pointer_sum: u32 = 0;
    for (pointer) |value| pointer_sum += value;
    assert(pointer_sum == 0 + 1 + 2, @src());
    assert(pointed.at == 3, @src());

    cursor = 0;
    const view = ConstView{ .cursor = &cursor, .end = 2 };
    const view_ptr = &view;
    var const_ptr_sum: u32 = 0;
    for (view_ptr) |value| const_ptr_sum += value;
    assert(const_ptr_sum == 0 + 1, @src());
    assert(cursor == 2, @src());

    // Const storage must be borrowed explicitly; a `Self` receiver only loads a
    // copy of the borrowed value on each call.
    const const_value = ByValue{ .value = 6 };
    var const_sum: u32 = 0;
    for (&const_value) |value| {
        assert(value == 6, @src());
        const_sum += 1;
        if (const_sum == 2) break;
    }
    assert(const_sum == 2, @src());

    // `Self` over a const borrow of a `*const Self` view.
    cursor = 0;
    const const_view = ConstView{ .cursor = &cursor, .end = 2 };
    var const_view_sum: u32 = 0;
    for (&const_view) |value| const_view_sum += value;
    assert(const_view_sum == 0 + 1, @src());
    assert(cursor == 2, @src());
}

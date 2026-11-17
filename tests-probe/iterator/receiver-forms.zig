// The three receiver forms bound what `next` may change: `Self` receives a copy
// and cannot advance the iterator object's own fields, `*Self` can, and
// `*const Self` cannot touch them either but avoids copying a large value.
// All three can advance external state through a pointer field.
// Coverage: repeat-style `Self` plus `break`; `Self` with an external cursor;
// `*const Self` with an external cursor; `Self` reached through a pointer
// operand; a borrow of `Self` still does not advance the object.
const assert = @import("lib/assert.zig").assert;

var repeat_calls: u32 = 0;

const Repeat = struct {
    value: u32,

    fn next(self: Repeat) ?u32 {
        repeat_calls += 1;
        return self.value;
    }
};

const ExternalCursor = struct {
    cursor: *u32,
    end: u32,

    fn next(self: ExternalCursor) ?u32 {
        if (self.cursor.* == self.end) return null;
        const value = self.cursor.*;
        self.cursor.* += 1;
        return value;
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

const ByValue = struct {
    value: u32,

    fn next(self: ByValue) ?u32 {
        return self.value;
    }
};

pub fn main() void {
    var repeat = Repeat{ .value = 42 };
    repeat.value += 0;
    var repeat_count: u32 = 0;
    // `Self` cannot advance an own field, so a repeated value needs `break`; the
    // named storage is borrowed explicitly.
    for (&repeat) |value| {
        assert(value == 42, @src());
        repeat_count += 1;
        if (repeat_count == 3) break;
    }
    assert(repeat_count == 3, @src());
    assert(repeat_calls == 3, @src());
    assert(repeat.value == 42, @src());

    // Borrowing a `Self` iterator shares the storage but still cannot advance an
    // own field; only the read location changes.
    var borrowed_count: u32 = 0;
    for (&repeat) |value| {
        assert(value == 42, @src());
        borrowed_count += 1;
        if (borrowed_count == 2) break;
    }
    assert(borrowed_count == 2, @src());
    assert(repeat.value == 42, @src());
    assert(repeat_calls == 5, @src());

    var cursor: u32 = 0;
    var external_sum: u32 = 0;
    for (ExternalCursor{ .cursor = &cursor, .end = 3 }) |value| external_sum += value;
    assert(external_sum == 0 + 1 + 2, @src());
    assert(cursor == 3, @src());

    cursor = 0;
    var const_sum: u32 = 0;
    for (ConstView{ .cursor = &cursor, .end = 3 }) |value| const_sum += value;
    assert(const_sum == 0 + 1 + 2, @src());
    assert(cursor == 3, @src());

    // A mutable local with a `*const Self` receiver is borrowed explicitly; the
    // pointee cannot advance an own field, but its external cursor still moves.
    var const_local_cursor: u32 = 0;
    var const_local = ConstView{ .cursor = &const_local_cursor, .end = 2 };
    const_local.end += 0;
    var const_local_sum: u32 = 0;
    for (&const_local) |value| const_local_sum += value;
    assert(const_local_sum == 0 + 1, @src());
    assert(const_local_cursor == 2, @src());

    var pointed_cursor: u32 = 0;
    const view = ConstView{ .cursor = &pointed_cursor, .end = 2 };
    const view_ptr = &view;
    var ptr_sum: u32 = 0;
    for (view_ptr) |value| ptr_sum += value;
    assert(ptr_sum == 0 + 1, @src());
    assert(pointed_cursor == 2, @src());

    const by_value = ByValue{ .value = 9 };
    const by_value_ptr = &by_value;
    var by_value_count: u32 = 0;
    for (by_value_ptr) |value| {
        assert(value == 9, @src());
        by_value_count += 1;
        if (by_value_count == 2) break;
    }
    assert(by_value_count == 2, @src());
}

// Stored iterators follow the same value/pointer rule as every other operand: a
// stored expression (local, parameter, capture, field, element, global, `p.*`,
// `it.?`, `@field`) is a value operand copied into the loop's slot, while its
// `&` form or a pointer is a pointer operand borrowed in place.
// Coverage: value copies for each stored shape with a `*Self` receiver (the source
// value does not move); explicit borrows of a mutable field, array element,
// and global; a const field read through a `*const Self` receiver.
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

const ReadOnly = struct {
    cursor: *u32,
    end: u32,

    fn next(self: *const ReadOnly) ?u32 {
        if (self.cursor.* == self.end) return null;
        const value = self.cursor.*;
        self.cursor.* += 1;
        return value;
    }
};

const Holder = struct {
    it: Counter,
};

const ReadOnlyHolder = struct {
    it: ReadOnly,
};

fn makeHolder() Holder {
    return .{ .it = .{ .end = 2 } };
}

fn makeArray() [2]Counter {
    return .{ .{ .end = 2 }, .{ .end = 1 } };
}

fn sumParameter(it: Counter) u32 {
    var first: u32 = 0;
    for (it) |value| first += value;
    var second: u32 = 0;
    for (it) |value| second += value;
    return first + second;
}

var global_counter = Counter{ .end = 3 };
var global_value_counter = Counter{ .end = 2 };

pub fn main() void {
    // A const local is a value operand: the copy lives in a mutable slot, so
    // `next(*Self)` is legal even though `&it` would be `*const Counter`.
    const const_local = Counter{ .end = 2 };
    var const_local_sum: u32 = 0;
    for (const_local) |value| const_local_sum += value;
    assert(const_local_sum == 0 + 1, @src());
    assert(const_local.at == 0, @src());

    // A parameter is a value binding; the loop copies it, so two loops over the
    // same parameter each see the full sequence.
    assert(sumParameter(.{ .end = 2 }) == 2 * (0 + 1), @src());

    // A capture is a value binding; the loop's copy is mutable even though the
    // capture itself is const.
    const captured: ?Counter = .{ .end = 2 };
    if (captured) |it| {
        var first: u32 = 0;
        for (it) |value| first += value;
        var second: u32 = 0;
        for (it) |value| second += value;
        assert(first == 0 + 1, @src());
        assert(second == 0 + 1, @src());
    }

    // An optional unwrap names a value; the copy is the loop's, so the source
    // optional payload is untouched.
    const optional_counter: ?Counter = .{ .end = 2 };
    var optional_sum: u32 = 0;
    for (optional_counter.?) |value| optional_sum += value;
    assert(optional_sum == 0 + 1, @src());
    assert(optional_counter.?.at == 0, @src());

    // A field and its `@field` spelling are value operands: the loop copies the
    // field value and `*Self` advances only that copy.
    var field_holder = Holder{ .it = .{ .end = 2 } };
    field_holder.it.at += 0;
    var field_value_sum: u32 = 0;
    for (field_holder.it) |value| field_value_sum += value;
    assert(field_value_sum == 0 + 1, @src());
    assert(field_holder.it.at == 0, @src());

    var builtin_holder = Holder{ .it = .{ .end = 2 } };
    builtin_holder.it.at += 0;
    var builtin_sum: u32 = 0;
    for (@field(builtin_holder, "it")) |value| builtin_sum += value;
    assert(builtin_sum == 0 + 1, @src());
    assert(builtin_holder.it.at == 0, @src());

    // A field of a value expression has no storage to borrow, so the loop takes
    // a copy.
    var rvalue_field_sum: u32 = 0;
    for (makeHolder().it) |value| rvalue_field_sum += value;
    assert(rvalue_field_sum == 0 + 1, @src());

    // An array element is a value operand; two loops over the same const element
    // each start from a fresh copy.
    const elements = [_]Counter{ .{ .end = 2 }, .{ .end = 3 } };
    var element_sum: u32 = 0;
    for (elements[0]) |value| element_sum += value;
    assert(element_sum == 0 + 1, @src());
    var element_again: u32 = 0;
    for (elements[0]) |value| element_again += value;
    assert(element_again == 0 + 1, @src());

    // An element of a value expression is a value operand too.
    var rvalue_element_sum: u32 = 0;
    for (makeArray()[0]) |value| rvalue_element_sum += value;
    assert(rvalue_element_sum == 0 + 1, @src());

    // A global is a value operand when written without `&`; the copy keeps the
    // global at its starting state.
    global_value_counter.at = 0;
    var global_value_sum: u32 = 0;
    for (global_value_counter) |value| global_value_sum += value;
    assert(global_value_sum == 0 + 1, @src());
    assert(global_value_counter.at == 0, @src());

    // `p.*` names the pointee value: the loop copies it. Passing `p` itself is
    // the pointer operand that borrows the pointee.
    var deref_target = Counter{ .end = 2 };
    deref_target.at += 0;
    const deref_pointer = &deref_target;
    var deref_sum: u32 = 0;
    for (deref_pointer.*) |value| deref_sum += value;
    assert(deref_sum == 0 + 1, @src());
    assert(deref_target.at == 0, @src());
    var deref_borrow_sum: u32 = 0;
    for (deref_pointer) |value| deref_borrow_sum += value;
    assert(deref_borrow_sum == 0 + 1, @src());
    assert(deref_target.at == 2, @src());

    var holder = Holder{ .it = .{ .end = 2 } };
    var field_sum: u32 = 0;
    for (&holder.it) |value| field_sum += value;
    assert(field_sum == 0 + 1, @src());
    assert(holder.it.at == 2, @src());

    var items = [_]Counter{ .{ .end = 3 }, .{ .end = 1 } };
    var elem_sum: u32 = 0;
    for (&items[0]) |value| elem_sum += value;
    assert(elem_sum == 0 + 1 + 2, @src());
    assert(items[0].at == 3, @src());

    var borrowed_sum: u32 = 0;
    for (&items[1]) |value| borrowed_sum += value;
    assert(borrowed_sum == 0, @src());
    assert(items[1].at == 1, @src());

    var global_sum: u32 = 0;
    for (&global_counter) |value| global_sum += value;
    assert(global_sum == 0 + 1 + 2, @src());
    assert(global_counter.at == 3, @src());

    // `&const_field` is a `*const` borrow; the `*const Self` receiver reads it
    // without claiming mutability and still advances the external storage.
    var read_cursor: u32 = 0;
    const read_only_holder = ReadOnlyHolder{ .it = .{ .cursor = &read_cursor, .end = 2 } };
    var read_sum: u32 = 0;
    for (&read_only_holder.it) |value| read_sum += value;
    assert(read_sum == 0 + 1, @src());
    assert(read_cursor == 2, @src());
}

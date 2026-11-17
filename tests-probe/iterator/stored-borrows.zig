// A value iterator stored in a field, array element, or global is a value-typed
// place: a bare `for (place)` is rejected, and an explicit `&` borrows that
// storage so `next(*Self)` advances the object the user can still observe.
// Coverage: mutable field, mutable array element, and mutable global borrowed in
// place; a const field read through a `*const Self` receiver.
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

var global_counter = Counter{ .end = 3 };

pub fn main() void {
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

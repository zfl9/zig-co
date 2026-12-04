// `next` may return `?*T`: the loop yields the pointer itself, and a normal
// capture `|x|` already provides mutable access to the target. `|*x|` is
// rejected (see the reject corpus) because an iterator yields values, not
// stable element storage.
// Coverage: `?*T` mutation through `|x|`; `?*const T` read through `|x|`.
const assert = @import("lib/assert.zig").assert;

const MutablePointers = struct {
    data: [3]u32 = .{ 1, 2, 3 },
    at: u32 = 0,

    fn next(self: *MutablePointers) ?*u32 {
        if (self.at == self.data.len) return null;
        const pointer = &self.data[self.at];
        self.at += 1;
        return pointer;
    }
};

const ConstPointers = struct {
    cursor: *u32,
    data: [2]u32 = .{ 7, 8 },

    // The cursor lives outside the object: `*const Self` may not advance an own
    // field, but it can advance state the field points at.
    fn next(self: *const ConstPointers) ?*const u32 {
        if (self.cursor.* == self.data.len) return null;
        const pointer = &self.data[self.cursor.*];
        self.cursor.* += 1;
        return pointer;
    }
};

pub fn main() void {
    var mutable = MutablePointers{};
    var doubled: u32 = 0;
    for (&mutable) |pointer| {
        pointer.* *= 2;
        doubled += pointer.*;
    }
    assert(doubled == 2 + 4 + 6, @src());
    assert(mutable.data[0] == 2 and mutable.data[2] == 6, @src());

    var cursor: u32 = 0;
    const pointers = ConstPointers{ .cursor = &cursor };
    var const_total: u32 = 0;
    for (&pointers) |pointer| const_total += pointer.*;
    assert(const_total == 7 + 8, @src());
}

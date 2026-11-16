// A value iterator stored in a field, array element, or global is an owned copy
// in v1 when the operand is not an explicit borrow. next(*Self) advances only
// the loop's copy; the storage keeps its original position.
// Coverage: mutable field, mutable array element, mutable global; an explicit
// borrow of the element storage for contrast.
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

const Holder = struct {
    it: Counter,
};

var global_counter = Counter{ .end = 3 };

pub fn main() void {
    var holder = Holder{ .it = .{ .end = 2 } };
    var field_sum: u32 = 0;
    for (holder.it) |value| field_sum += value;
    assert(field_sum == 0 + 1, @src());
    assert(holder.it.at == 0, @src());
    holder.it.at = 9;

    var items = [_]Counter{ .{ .end = 3 }, .{ .end = 1 } };
    var elem_sum: u32 = 0;
    for (items[0]) |value| elem_sum += value;
    assert(elem_sum == 0 + 1 + 2, @src());
    assert(items[0].at == 0, @src());

    var global_sum: u32 = 0;
    for (global_counter) |value| global_sum += value;
    assert(global_sum == 0 + 1 + 2, @src());
    assert(global_counter.at == 0, @src());

    // The same element storage advances when the operand is an explicit borrow.
    var borrowed_sum: u32 = 0;
    for (&items[1]) |value| borrowed_sum += value;
    assert(borrowed_sum == 0, @src());
    assert(items[1].at == 1, @src());
}

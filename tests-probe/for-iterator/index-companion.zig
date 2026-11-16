// An iterator may be paired with an unbounded index range only: the iterator
// decides when the loop stops and the index just counts. The range contributes
// no length and may appear before or after the iterator.
// Coverage: `for (it, 0..)`, `for (0.., it)`, discarded item with a live index,
// nested loops each owning their own iterator state.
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

fn makeCounter(end: u32) Counter {
    return .{ .end = end };
}

pub fn main() void {
    var weighted: u32 = 0;
    for (makeCounter(4), 0..) |value, index| {
        weighted += value * 10 + @as(u32, @intCast(index));
    }
    assert(weighted == (0 * 10 + 0) + (1 * 10 + 1) + (2 * 10 + 2) + (3 * 10 + 3), @src());

    var reversed: u32 = 0;
    for (0.., makeCounter(3)) |index, value| {
        reversed += value * 10 + @as(u32, @intCast(index));
    }
    assert(reversed == (0 * 10 + 0) + (1 * 10 + 1) + (2 * 10 + 2), @src());

    var last_index: usize = 0;
    var item_count: usize = 0;
    for (makeCounter(5), 0..) |_, index| {
        last_index = index;
        item_count += 1;
    }
    assert(item_count == 5, @src());
    assert(last_index == 4, @src());

    var nested: u32 = 0;
    for (makeCounter(2), 0..) |outer, outer_index| {
        for (makeCounter(3), 0..) |inner, inner_index| {
            nested += outer * 100 + @as(u32, @intCast(outer_index)) * 10 + inner + @as(u32, @intCast(inner_index));
        }
    }
    assert(nested == (0 * 100 + 0 * 10 + 0 + 0) + (0 * 100 + 0 * 10 + 1 + 1) + (0 * 100 + 0 * 10 + 2 + 2) +
        (1 * 100 + 1 * 10 + 0 + 0) + (1 * 100 + 1 * 10 + 1 + 1) + (1 * 100 + 1 * 10 + 2 + 2), @src());
}

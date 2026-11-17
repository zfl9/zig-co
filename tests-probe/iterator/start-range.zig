// The unbounded index range may start anywhere: `for (it, 1..)` counts 1, 2, 3, ... while the
// iterator alone decides when the loop stops. A non-zero start makes the range contribute the
// counter's base value to the capture, so it must not be mistaken for a length operand.
// Coverage: `for (it, 1..)`, the same with a discarded item, and a nested pair of started ranges.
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
    var summed: u32 = 0;
    var last_index: usize = 0;
    for (makeCounter(3), 1..) |value, index| {
        summed += value * 10 + @as(u32, @intCast(index));
        last_index = index;
    }
    assert(summed == (0 * 10 + 1) + (1 * 10 + 2) + (2 * 10 + 3), @src());
    assert(last_index == 3, @src());

    var count: usize = 0;
    for (makeCounter(2), 5..) |_, index| {
        assert(index == 5 + count, @src());
        count += 1;
    }
    assert(count == 2, @src());

    // Nested loops whose ranges start at different bases: each capture counts from its own base
    // while both iterators advance independently.
    var nested: u32 = 0;
    for (makeCounter(2), 10..) |outer, outer_index| {
        for (makeCounter(2), 20..) |inner, inner_index| {
            nested += outer * 100 + @as(u32, @intCast(outer_index)) * 10 + inner + @as(u32, @intCast(inner_index));
        }
    }
    assert(nested == (0 * 100 + 10 * 10 + 0 + 20) + (0 * 100 + 10 * 10 + 1 + 21) +
        (1 * 100 + 11 * 10 + 0 + 20) + (1 * 100 + 11 * 10 + 1 + 21), @src());
}

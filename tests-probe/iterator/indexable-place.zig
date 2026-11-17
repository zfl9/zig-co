// Indexable operands keep their existing value semantics. The loop classifies
// them before the iterator rules, so a value-typed place such as an array or a
// slice variable is not mistaken for a stored iterator operand.
// Coverage: mutable array place, const array place, slice place, pointer to
// array, and an array element projection used as an indexable operand.
const assert = @import("lib/assert.zig").assert;

pub fn main() void {
    var values = [_]u32{ 1, 2, 3 };
    var array_sum: u32 = 0;
    for (values) |value| array_sum += value;
    assert(array_sum == 1 + 2 + 3, @src());

    const const_values = [_]u32{ 4, 5 };
    var const_sum: u32 = 0;
    for (const_values) |value| const_sum += value;
    assert(const_sum == 4 + 5, @src());

    const slice = values[0..];
    var slice_sum: u32 = 0;
    for (slice) |value| slice_sum += value;
    assert(slice_sum == 1 + 2 + 3, @src());

    const pointer = &values;
    var pointer_sum: u32 = 0;
    for (pointer) |value| pointer_sum += value;
    assert(pointer_sum == 1 + 2 + 3, @src());

    const nested = [_][2]u32{ .{ 1, 2 }, .{ 3, 4 } };
    var element_sum: u32 = 0;
    for (nested[1]) |value| element_sum += value;
    assert(element_sum == 3 + 4, @src());
}

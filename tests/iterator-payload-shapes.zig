// Optional children are ordinary payload values: an inner null is data, not
// termination, and an uninhabited child can only terminate the loop.
// Coverage: `??u32` with an inner null and an inner value; `?noreturn`.
const assert = @import("lib/assert.zig").assert;

const DoubleOptional = struct {
    at: u32 = 0,

    fn next(self: *@This()) ??u32 {
        self.at += 1;
        return switch (self.at) {
            1 => @as(?u32, null),
            2 => @as(?u32, 7),
            else => null,
        };
    }
};

const Never = struct {
    at: u32 = 0,

    fn next(self: *@This()) ?noreturn {
        self.at += 1;
        return null;
    }
};

pub fn main() void {
    var saw_inner_null = false;
    var saw_inner_value = false;
    for (DoubleOptional{}) |value| {
        if (value) |inner| {
            assert(inner == 7, @src());
            saw_inner_value = true;
        } else {
            saw_inner_null = true;
        }
    }
    assert(saw_inner_null, @src());
    assert(saw_inner_value, @src());

    var ran = false;
    for (Never{}) |_| ran = true;
    assert(!ran, @src());
}

// Direct-return z_call chain: leaf -> middle -> outer, all "return z_call ...". The value is a
// runtime-bit type, so direct delivery should thread the same result location through every
// layer and end at the spawned task's state.done payload. Expect the marker value unchanged.
const std = @import("std");

const marker: u32 = 0xA11A5;

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

z_fn leaf() u32 {
    _ = @yield();
    return marker;
}

z_fn middle() u32 {
    return z_call leaf();
}

z_fn outer() u32 {
    return z_call middle();
}

pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const allocator = gpa_state.allocator();
    const task = try @spawn(allocator, outer, .{});
    while (task.state == .yielded) @resume(task, .{});
    switch (task.state) {
        .done => |value| if (value != marker) return error.BadResult,
        else => return error.NotDone,
    }
}

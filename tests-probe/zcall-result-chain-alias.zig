// Direct-return zcall chain: leaf -> middle -> outer, all "return zcall ...". The value is a
// runtime-bit type, so direct delivery should thread the same result location through every
// layer and end at the spawned task's state.done payload. Expect the marker value unchanged.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

const marker: u32 = 0xA11A5;

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn leaf() u32 {
    @yield();
    return marker;
}

zfn middle() u32 {
    return zcall leaf();
}

zfn outer() u32 {
    return zcall middle();
}

pub fn main() !void {
    var gpa_state: Heap = .{};
    defer gpa_state.deinit();
    const allocator = gpa_state.allocator();
    const task = try @spawn(allocator, outer, .{});
    defer task.free(allocator);
    while (task.state == .yielded) @resume(task, {});
    switch (task.state) {
        .done => |value| if (value != marker) return error.BadResult,
        else => return error.NotDone,
    }
}

// A zfn whose zcall sites all pass empty parameter tuples. No shared StackParams storage and no
// merge block parameter may be created: every call's fourth argument is the typed null constant.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn one() u32 {
    @yield();
    return 1;
}

zfn two() u32 {
    @yield();
    return 2;
}

zfn worker() u32 {
    return @as(u32, zcall one()) +% @as(u32, zcall two());
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const task = try @spawn(alloc, worker, .{});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, {});
    const got = switch (task.state) {
        .done => |value| value,
        else => return error.NotDone,
    };
    if (got != 3) return error.ValueMismatch;
}

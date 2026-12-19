// The local is initialized after the first zcall, but a second zcall suspends between the
// initializing store and the read: the later use is in another segment, so the storage stays in the
// frame even when the initializing store is the earliest non-silent use.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn leaf(v: u32) u32 {
    @yield();
    return v;
}

zfn worker() u32 {
    var x: u32 = zcall leaf(11);
    _ = &x;
    _ = zcall leaf(1);
    return x;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const task = try @spawn(alloc, worker, .{});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, {});
    switch (task.state) {
        .done => |value| if (value != 11) @panic("cross-segment initialized local"),
        else => @panic("task did not finish"),
    }
}

// A local initialized by a suspending zcall has no observable use before its initializing store.
// The entry-zone alloca is reissued on every drive, so the initializing store anchors the local's
// live range: every later use shares that segment and the storage stays on the stack.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn leaf(v: u32) u32 {
    @yield();
    return v + 1;
}

zfn worker() u32 {
    var x: u32 = zcall leaf(7);
    _ = &x;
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
        .done => |value| if (value != 8) @panic("initialized zcall local"),
        else => @panic("task did not finish"),
    }
}

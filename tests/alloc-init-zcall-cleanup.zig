// A deferred block takes the local's address from the cancel cleanup body. The cleanup arm is
// entered from the zcall's cancel edge, a separate drive that never ran the initializing store, so
// the local cannot be anchored at that store and stays in the frame.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn leaf() u32 {
    @yield();
    return 5;
}

zfn worker() u32 {
    var x: u32 = undefined;
    defer {
        _ = &x;
    }
    x = zcall leaf();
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
        .done => |value| if (value != 5) @panic("cancel cleanup initialized local"),
        else => @panic("task did not finish"),
    }
}

// A single-store local read twice in one segment, with the second load passed as a zcall argument.
// `forwardAllocLoads` forwards that argument load to the first load; the emitter reads the site's
// operands from the live inner `.call`, so the child frame is filled from the surviving load.
// Expect 15.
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

zfn worker(n: u32) u32 {
    var x: u32 = n + 3;
    const p = &x;
    const first = p.* + 1;
    const second = zcall leaf(p.*);
    return first + second;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const task = try @spawn(alloc, worker, .{@as(u32, 4)});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, {});
    switch (task.state) {
        .done => |got| if (got != 15) return error.Want15,
        else => return error.NotDone,
    }
}

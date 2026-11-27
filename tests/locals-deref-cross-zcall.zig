const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
zfn leaf() u32 {
    @yield();
    return 3;
}
zfn worker() u32 {
    var x: u32 = 10;
    const p: *u32 = &x;
    _ = zcall leaf();
    p.* += 5;
    return x;
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const task = try @spawn(alloc, worker, .{});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, {});
    if (task.state.done != 15) return error.Want15;
}

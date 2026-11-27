const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
zfn callee(x: u32) u32 {
    @yield();
    @yield();
    return x * 2;
}
zfn caller() u32 {
    const r = zcall callee(21);
    return r + 1;
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const task = try @spawn(alloc, caller, .{});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, {});
    if (task.state.done != 43) return error.ValueMismatch;
}

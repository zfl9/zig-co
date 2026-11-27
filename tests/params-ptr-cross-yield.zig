const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// pointer parameter across a suspend: dereferenced after @yield
zfn worker(ptr: *u32) u32 {
    ptr.* = 10;
    _ = @yield();
    ptr.* += 5;
    return ptr.*;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    var x: u32 = 0;
    const rt = try @spawn(alloc, worker, .{&x});
    defer rt.free(alloc);
    var n: u32 = 0;
    while (rt.state == .yielded) {
        @resume(rt, .{});
        n += 1;
    }
    std.debug.print("t:{d} x={d} r={d}\n", .{ n, x, rt.state.done });
    if (x != 15 or rt.state.done != 15) return error.PointerParamMismatch;
}

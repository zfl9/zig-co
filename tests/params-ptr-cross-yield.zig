const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// pointer parameter across a suspend: dereferenced after @yield
z_fn worker(ptr: *u32) u32 {
    ptr.* = 10;
    _ = @yield();
    ptr.* += 5;
    return ptr.*;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    var x: u32 = 0;
    const rt = try @spawn(alloc, worker, .{&x});
    var n: u32 = 0;
    while (rt.state == .yielded) {
        @resume(rt, .{});
        n += 1;
    }
    std.debug.print("t:{d} x={d} r={d}\n", .{ n, x, rt.state.done });
    if (x != 15 or rt.state.done != 15) return error.PointerParamMismatch;
}
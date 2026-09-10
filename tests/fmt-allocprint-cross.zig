const std = @import("std");
pub const ztask_meta = struct {
    pub const ResultType = anyerror![]u8;
    pub const ResumeArg = struct {};
};
// Format string construction across a suspend (a real async IO scenario: building a message in two segments)
z_fn leaf(v: u32) u32 { _ = @yield(); return v; }
// NOTE: split for mix: the second suspension moves into build, keeping both
// segments (mid still crosses a suspension as a parameter).
z_fn build(alloc2: std.mem.Allocator, mid: u32) anyerror![]u8 {
    _ = @yield();
    const head = std.fmt.allocPrint(alloc2, "{d}-", .{mid}) catch return error.OutOfMemory;
    defer alloc2.free(head);
    return std.fmt.allocPrint(alloc2, "{s}{d}!", .{ head, mid * 2 });
}
z_fn worker(alloc2: std.mem.Allocator, a: u32) anyerror![]u8 {
    const mid = z_call leaf(a);
    return z_call build(alloc2, mid);
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{ alloc, @as(u32, 21) });
    while (rt.state == .yielded) @resume(rt, .{});
    const s = try rt.state.done;
    defer alloc.free(s);
    if (!std.mem.eql(u8, s, "21-42!")) return error.ContentMismatch;
}

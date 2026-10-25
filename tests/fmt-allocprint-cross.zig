const std = @import("std");
pub const ZTaskContext = struct {
    // The unit's root type: @spawn requires the target's return type to equal this exactly.
    pub const Result = anyerror![]u8;
    pub const ResumeArg = struct {};
};
// Format string construction across a suspend (a real async IO scenario: building a message in two segments)
z_fn leaf(v: u32) u32 {
    _ = @yield();
    return v;
}
// The spec's z-element classification forbids mixing z_call and @yield in one body: the bare
// suspension becomes a call into this leaf, which suspends the same number of times (z_call
// only connects; the leaf owns the parking).
z_fn yield_leaf() void {
    _ = @yield();
}
z_fn worker(alloc2: std.mem.Allocator, a: u32) anyerror![]u8 {
    const mid = z_call leaf(a);
    _ = z_call yield_leaf();
    const head = std.fmt.allocPrint(alloc2, "{d}-", .{mid}) catch return error.OutOfMemory;
    defer alloc2.free(head);
    return std.fmt.allocPrint(alloc2, "{s}{d}!", .{ head, mid * 2 });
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

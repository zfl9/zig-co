const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    // The unit's root type: @spawn requires the target's return type to equal this exactly.
    pub const Result = anyerror![]u8;
    pub const ResumeArg = struct {};
};
// Format string construction across a suspend (a real async IO scenario: building a message in two segments)
zfn leaf(v: u32) u32 {
    _ = @yield();
    return v;
}
// The spec's z-element classification forbids mixing zcall and @yield in one body: the bare
// suspension becomes a call into this leaf, which suspends the same number of times (zcall
// only connects; the leaf owns the parking).
zfn yield_leaf() void {
    _ = @yield();
}
zfn worker(alloc2: std.mem.Allocator, a: u32) anyerror![]u8 {
    const mid = zcall leaf(a);
    _ = zcall yield_leaf();
    const head = std.fmt.allocPrint(alloc2, "{d}-", .{mid}) catch return error.OutOfMemory;
    defer alloc2.free(head);
    return std.fmt.allocPrint(alloc2, "{s}{d}!", .{ head, mid * 2 });
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const task = try @spawn(alloc, worker, .{ alloc, @as(u32, 21) });
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, .{});
    const s = try task.state.done;
    defer alloc.free(s);
    if (!std.mem.eql(u8, s, "21-42!")) return error.ContentMismatch;
}

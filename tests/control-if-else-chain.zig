const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = error{}!u8;
    pub const ResumeArg = struct {};
};
zfn grade(s: u32) []const u8 {
    _ = @yield();
    return switch (s) {
        0...59 => "F",
        60...89 => "B",
        else => "A",
    };
}
// The spec's z-element classification forbids mixing zcall and @yield in one body: the bare
// suspension becomes a call into this leaf, which suspends the same number of times (zcall
// only connects; the leaf owns the parking).
zfn yield_leaf() void {
    _ = @yield();
}
// Spelled out because a zfn's return type must be resolvable at its declaration, so an inferred
// error set is rejected there; this body cannot fail, so the inferred set is the empty one.
zfn worker(s: u32) error{}!u8 {
    const g = zcall grade(s);
    _ = zcall yield_leaf();
    return @intCast(g.len);
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const task = try @spawn(alloc, worker, .{@as(u32, 75)});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, .{});
    if ((try task.state.done) != 1) return error.WantLen1;
}

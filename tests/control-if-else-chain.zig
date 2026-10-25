const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = error{}!u8;
    pub const ResumeArg = struct {};
};
z_fn grade(s: u32) []const u8 {
    _ = @yield();
    return switch (s) {
        0...59 => "F",
        60...89 => "B",
        else => "A",
    };
}
// The spec's z-element classification forbids mixing z_call and @yield in one body: the bare
// suspension becomes a call into this leaf, which suspends the same number of times (z_call
// only connects; the leaf owns the parking).
z_fn yield_leaf() void {
    _ = @yield();
}
// Spelled out because a z_fn's return type must be resolvable at its declaration, so an inferred
// error set is rejected there; this body cannot fail, so the inferred set is the empty one.
z_fn worker(s: u32) error{}!u8 {
    const g = z_call grade(s);
    _ = z_call yield_leaf();
    return @intCast(g.len);
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{@as(u32, 75)});
    while (rt.state == .yielded) @resume(rt, .{});
    if ((try rt.state.done) != 1) return error.WantLen1;
}

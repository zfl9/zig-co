const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = error{ BadA, BadB }!u16;
    pub const ResumeArg = struct {};
};
z_fn which(take_first: bool) []const u8 {
    _ = @yield();
    return if (take_first) "alpha" else "beta";
}
// NOTE: the error set is spelled out so the spawn signatures name one root result type; an
// inferred set works in a z_fn too (tests/zfn-inferred-errset-fs-write.zig).
// The spec's z-element classification forbids mixing z_call and @yield in one body: the bare
// suspension becomes a call into this leaf, which suspends the same number of times (z_call
// only connects; the leaf owns the parking).
z_fn yield_leaf() void {
    _ = @yield();
}
z_fn worker() error{ BadA, BadB }!u16 {
    const a = z_call which(true);
    _ = z_call yield_leaf();
    const b = z_call which(false);
    if (!std.mem.eql(u8, a, "alpha")) return error.BadA;
    if (!std.mem.eql(u8, b, "beta")) return error.BadB;
    return @intCast(a.len * 10 + b.len);
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    if ((try rt.state.done) != 54) return error.Want54;
}

const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = error{ BadA, BadB }!u16;
    pub const ResumeArg = void;
};
zfn which(take_first: bool) []const u8 {
    @yield();
    return if (take_first) "alpha" else "beta";
}
// NOTE: the error set is spelled out so the spawn signatures name one root result type; an
// inferred set works in a zfn too (tests/zfn-inferred-error-set-fs-write.zig).
// The spec's z-element classification forbids mixing zcall and @yield in one body: the bare
// suspension becomes a call into this leaf, which suspends the same number of times (zcall
// only connects; the leaf owns the parking).
zfn yield_leaf() void {
    @yield();
}
zfn worker() error{ BadA, BadB }!u16 {
    const a = zcall which(true);
    _ = zcall yield_leaf();
    const b = zcall which(false);
    if (!std.mem.eql(u8, a, "alpha")) return error.BadA;
    if (!std.mem.eql(u8, b, "beta")) return error.BadB;
    return @intCast(a.len * 10 + b.len);
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const task = try @spawn(alloc, worker, .{});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, {});
    if ((try task.state.done) != 54) return error.Want54;
}

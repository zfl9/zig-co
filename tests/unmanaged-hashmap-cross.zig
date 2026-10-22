// StringHashMapUnmanaged across a suspend: one put before and one after the yield.
// The root cause is the same as container-readonly -- the z_store_index fix.
const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = error{OutOfMemory}!u32;
    pub const ResumeArg = struct {};
};
// StringHashMapUnmanaged put/get across a suspend (control against p14's managed crash).
// Expect: 42.
// NOTE: the error set is spelled out so the spawn signatures name one root result type; an
// inferred set works in a z_fn too (tests/zfn-inferred-errset-fs-write.zig).
z_fn job(alloc2: std.mem.Allocator) error{OutOfMemory}!u32 {
    var m: std.StringHashMapUnmanaged(u32) = .empty;
    defer m.deinit(alloc2);
    try m.put(alloc2, "a", 40);
    _ = @yield();
    try m.put(alloc2, "b", 2);
    return m.get("a").? + m.get("b").?;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{gpa.allocator()});
    while (rt.state == .yielded) @resume(rt, .{});
    const got: u32 = try rt.state.done;
    if (got != 42) {
        std.debug.print("FAIL unmanaged-hashmap-cross: got {d} want 42\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok unmanaged-hashmap-cross: {d}\n", .{got});
}

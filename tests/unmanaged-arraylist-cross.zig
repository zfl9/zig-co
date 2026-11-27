// ArrayListUnmanaged append across a suspend: one append before and one
// after the yield. The root cause is the same as container-readonly -- the z_store_index fix.
const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = error{OutOfMemory}!u32;
    pub const ResumeArg = struct {};
};
// ArrayListUnmanaged (the 0.15 recommended form) append across a suspend.
// Expect: 42 (6*7).
// NOTE: the error set is spelled out so the spawn signatures name one root result type; an
// inferred set works in a zfn too (tests/zfn-inferred-errset-fs-write.zig).
zfn job(alloc2: std.mem.Allocator) error{OutOfMemory}!u32 {
    var list: std.ArrayListUnmanaged(u32) = .empty;
    defer list.deinit(alloc2);
    try list.append(alloc2, 6);
    _ = @yield();
    try list.append(alloc2, 7);
    return list.items[0] * list.items[1];
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const task = try @spawn(gpa.allocator(), job, .{gpa.allocator()});
    defer task.free(gpa.allocator());
    while (task.state == .yielded) @resume(task, .{});
    const got: u32 = try task.state.done;
    if (got != 42) {
        std.debug.print("FAIL unmanaged-arraylist-cross: got {d} want 42\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok unmanaged-arraylist-cross: {d}\n", .{got});
}

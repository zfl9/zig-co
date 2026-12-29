// StringHashMapUnmanaged across a suspend: one put before and one after the yield.
// The root cause is the same as container-readonly -- the z_store_index fix.
const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = error{OutOfMemory}!u32;
    pub const ResumeArg = void;
};
// StringHashMapUnmanaged put/get across a suspend (control for the managed `StringHashMap` case).
// Expect: 42.
// NOTE: the error set is spelled out so the spawn signatures name one root result type; an
// inferred set works in a zfn too (tests/zfn-inferred-error-set-fs-write.zig).
zfn job(alloc2: std.mem.Allocator) error{OutOfMemory}!u32 {
    var m: std.StringHashMapUnmanaged(u32) = .empty;
    defer m.deinit(alloc2);
    try m.put(alloc2, "a", 40);
    @yield();
    try m.put(alloc2, "b", 2);
    return m.get("a").? + m.get("b").?;
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const task = try @spawn(heap.allocator(), job, .{heap.allocator()});
    defer task.free(heap.allocator());
    while (task.state == .yielded) @resume(task, {});
    const got: u32 = try task.state.done;
    if (got != 42) {
        std.debug.print("FAIL unmanaged-hashmap-cross: got {d} want 42\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok unmanaged-hashmap-cross: {d}\n", .{got});
}

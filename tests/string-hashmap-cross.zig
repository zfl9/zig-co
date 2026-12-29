// A `std.StringHashMap(u32)` container living in a frame slot with `put`/`get` across a suspend:
// `a` = 40 before the yield, `b` = 2 after it. Expect 42.
//
// The error set is spelled out so the spawn signatures name one root result type; an inferred set
// works in a zfn too (`tests/zfn-inferred-error-set-fs-write.zig`).
const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = error{OutOfMemory}!u32;
    pub const ResumeArg = void;
};
zfn job(alloc2: std.mem.Allocator) error{OutOfMemory}!u32 {
    var m: std.StringHashMap(u32) = .init(alloc2);
    defer m.deinit();
    try m.put("a", 40);
    @yield();
    try m.put("b", 2);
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
        std.debug.print("FAIL string-hashmap-cross: got {d} want 42\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok string-hashmap-cross: {d}\n", .{got});
}

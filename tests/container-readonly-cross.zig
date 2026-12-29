// A container read across a suspend: append 6 to an `ArrayListUnmanaged` before the yield, then
// read `items[0]` after it. Expect 42 (6 * 7).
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
    var list: std.ArrayListUnmanaged(u32) = .empty;
    defer list.deinit(alloc2);
    try list.append(alloc2, 6);
    @yield();
    const v = list.items[0];
    return v * 7;
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const task = try @spawn(heap.allocator(), job, .{heap.allocator()});
    defer task.free(heap.allocator());
    while (task.state == .yielded) @resume(task, {});
    const got: u32 = try task.state.done;
    if (got != 42) {
        std.debug.print("FAIL container-readonly-cross: got {d} want 42\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok container-readonly-cross: {d}\n", .{got});
}

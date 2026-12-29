// Generic method calls (`Allocator.alloc`/`free`) with two allocations across a suspend: each
// allocation is held across the suspension and freed by defer. Expect 42 (6 + 36).
const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = error{OutOfMemory}!u32;
    pub const ResumeArg = void;
};
// The error set is spelled out so the spawn signatures name one root result type; an inferred set
// works in a zfn too (`tests/zfn-inferred-error-set-fs-write.zig`).
zfn job(alloc2: std.mem.Allocator) error{OutOfMemory}!u32 {
    const p = try alloc2.alloc(u32, 4);
    defer alloc2.free(p);
    p[0] = 6;
    @yield();
    const q = try alloc2.alloc(u32, 4);
    defer alloc2.free(q);
    q[0] = 36;
    return p[0] + q[0];
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const task = try @spawn(heap.allocator(), job, .{heap.allocator()});
    defer task.free(heap.allocator());
    while (task.state == .yielded) @resume(task, {});
    const got: u32 = try task.state.done;
    if (got != 42) {
        std.debug.print("FAIL allocator-alloc-free-cross: got {d} want 42\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok allocator-alloc-free-cross: {d}\n", .{got});
}

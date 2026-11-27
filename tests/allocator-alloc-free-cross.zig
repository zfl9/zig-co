// Graduated: method-level generic instantiation (Allocator.alloc/free ret_ty depends on the method's own
// generic parameter T; the call site evaluates a comptime argument -> generic_inst_map -> declaration-file
// slice resolveGenericBody) plus cross-segment spill (try wrapping / snapshot-guard
// pointer-derived writes
// admitted / a dedicated airArg entry slot) now yields 42.
const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = error{OutOfMemory}!u32;
    pub const ResumeArg = struct {};
};
// allocator.alloc/free (generic method calls) across a suspend with two allocations.
// Expect: 42 (6+36). Control from the same family as arena-alloc (a SYM-ZERO crash).
// NOTE: the error set is spelled out so the spawn signatures name one root result type; an
// inferred set works in a zfn too (tests/zfn-inferred-errset-fs-write.zig).
zfn job(alloc2: std.mem.Allocator) error{OutOfMemory}!u32 {
    const p = try alloc2.alloc(u32, 4);
    defer alloc2.free(p);
    p[0] = 6;
    _ = @yield();
    const q = try alloc2.alloc(u32, 4);
    defer alloc2.free(q);
    q[0] = 36;
    return p[0] + q[0];
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const task = try @spawn(gpa.allocator(), job, .{gpa.allocator()});
    defer task.free(gpa.allocator());
    while (task.state == .yielded) @resume(task, .{});
    const got: u32 = try task.state.done;
    if (got != 42) {
        std.debug.print("FAIL allocator-alloc-free-cross: got {d} want 42\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok allocator-alloc-free-cross: {d}\n", .{got});
}

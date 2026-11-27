// spill of method-chain intermediate values (arena.allocator() as the obj of alloc;
// across a suspend the ref reload re-referenced a dead value from an old segment, so the scan now
// spills method-chain intermediates, field_call)
// plus generic method ret_ty instantiation (zGenericMethodRetTy) now yields 42.
const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = error{OutOfMemory}!u32;
    pub const ResumeArg = struct {};
};
// std.heap.ArenaAllocator across a suspend with two allocations (the arena state crosses segments).
// Expect: 42 (5+37).
// NOTE: the error set is spelled out so the spawn signatures name one root result type; an
// inferred set works in a zfn too (tests/zfn-inferred-errset-fs-write.zig).
zfn job(alloc2: std.mem.Allocator) error{OutOfMemory}!u32 {
    var arena = std.heap.ArenaAllocator.init(alloc2);
    defer arena.deinit();
    const a = try arena.allocator().alloc(u32, 4);
    a[0] = 5;
    _ = @yield();
    const b = try arena.allocator().alloc(u32, 4);
    b[0] = 37;
    return a[0] + b[0];
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const task = try @spawn(gpa.allocator(), job, .{gpa.allocator()});
    defer task.free(gpa.allocator());
    while (task.state == .yielded) @resume(task, .{});
    const got: u32 = try task.state.done;
    if (got != 42) {
        std.debug.print("FAIL arena-alloc-cross: got {d} want 42\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok arena-alloc-cross: {d}\n", .{got});
}

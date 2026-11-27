// [V77] Two-level spawn: @spawn a second task inside a zfn body (root-cause fix).
// 2026-09-12 ruling: any @spawn'ed f IS a root zfn (wherever the spawn sits) and its
// R must equal the unit Result; the same f may also be zcall'ed (no conflict). This
// file exercises both roles of one function: `leaf` is spawned by `mid` (root zfn,
// R = !u32) and also called by `mid` through zcall (non-root callee).
// Blockers (all red here): (1) no pass claims a zfn body containing z_spawn (leaf gate
// bans spawn, compositor demands zcall, drive gate demands an ordinary fn); (2) `try` on a
// zcall result needs post-call-site control flow; (3) the pass must then lower a spawn inside a
// compositor. Minimal !u32 root spawn outside a zfn is green.
// History: the symtab crash was closed by an earlier fix round; the runtime infinite loop (the
// spawned task completion signal was not returned) was fixed alongside by normalized type
// resolution during replay plus memory-form suspend stores. The assertion below reflects the dual
// role: leaf(7) via @spawn (70) + leaf(4) via zcall (40) + 1 = 111.
const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = error{OutOfMemory}!u32;
    pub const ResumeArg = struct {};
};
zfn leaf(x: u32) error{OutOfMemory}!u32 {
    _ = @yield();
    return x * 10;
}
// NOTE: the error set is spelled out so the spawn signatures name one root result type; an
// inferred set works in a zfn too (tests/zfn-inferred-errset-fs-write.zig).
zfn mid(gpa: std.mem.Allocator) error{OutOfMemory}!u32 {
    const sub = try @spawn(gpa, leaf, .{7});
    defer sub.free(gpa);
    // wait for the spawned task to finish
    while (sub.state == .yielded) @resume(sub, .{});
    // leaf's second role: zcall callee (non-root; callee R is unrestricted there).
    const direct = try zcall leaf(4);
    return (try sub.state.done) + direct + 1;
}
pub fn main() !void {
    var gpa_state: Heap = .{};
    defer gpa_state.deinit();
    const gpa = gpa_state.allocator();
    const task = try @spawn(gpa, mid, .{gpa});
    defer task.free(gpa);
    while (task.state == .yielded) @resume(task, .{});
    const got: u32 = try task.state.done;
    if (got != 111) {
        std.debug.print("FAIL p01: got {d} want 111\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok p01: {d}\n", .{got});
}

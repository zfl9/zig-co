// [V77] Nested spawn tree: @spawn a subtask inside a z_fn body (root-cause fix).
// 2026-09-12 ruling: any @spawn'ed f IS a root actor (wherever the spawn sits) and its
// R must equal the unit Result; the same f may also be z_call'ed (no conflict). This
// file exercises both roles of one function: `leaf` is spawned by `mid` (root actor,
// R = !u32) and also called by `mid` through z_call (non-root callee).
// Blockers (all red here): (1) no pass claims a z_fn body containing z_spawn (leaf gate
// bans spawn, compositor demands z_call, drive gate demands a plain fn); (2) `try` on a
// z_call result needs post-call-site control flow; (3) the pass must then nest a driven
// child task inside a compositor. Minimal !u32 root spawn outside a z_fn is green.
// History: the symtab crash was closed by an earlier fix round; the runtime infinite loop (the subtask
// completion signal was not returned) was fixed alongside by normalized type resolution
// during replay plus memory-form suspend stores. The assertion below reflects the dual role:
// leaf(7) via @spawn (70) + leaf(4) via z_call (40) + 1 = 111.
const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = error{OutOfMemory}!u32;
    pub const ResumeArg = struct {};
};
z_fn leaf(x: u32) error{OutOfMemory}!u32 {
    _ = @yield();
    return x * 10;
}
// NOTE: the error set is spelled out so the spawn signatures name one root result type; an
// inferred set works in a z_fn too (tests/zfn-inferred-errset-fs-write.zig).
z_fn mid(gpa: std.mem.Allocator) error{OutOfMemory}!u32 {
    const sub = try @spawn(gpa, leaf, .{7});
    // wait for the subtask to finish
    while (sub.state == .yielded) @resume(sub, .{});
    // leaf's second role: z_call callee (non-root; callee R is unrestricted there).
    const direct = try z_call leaf(4);
    return (try sub.state.done) + direct + 1;
}
pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa = gpa_state.allocator();
    const rt = try @spawn(gpa, mid, .{gpa});
    while (rt.state == .yielded) @resume(rt, .{});
    const got: u32 = try rt.state.done;
    if (got != 111) {
        std.debug.print("FAIL p01: got {d} want 111\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok p01: {d}\n", .{got});
}

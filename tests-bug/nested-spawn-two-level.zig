// [V77] Nested spawn tree: @spawn a subtask inside a z_fn body (root-cause fix).
// 2026-09-12 verdicts: (1) the ResultType gate also constrains INNER spawns (leaf R
// u32 -> !u32, one line; unit-scoped meta admits one root type); (2) BLOCKED on a
// missing lowering path: no pass claims a z_fn body containing z_spawn (leaf gate
// bans spawn, compositor gate demands z_call, drive gate demands plain fn).
// Minimal !u32-unit spawn itself is green (tmp-q4). Awaits drive-layer spawn-in-zfn.
// History: the symtab crash was closed by the V73 A-G fixes; the runtime infinite loop (the subtask
// completion
// signal was not returned) was fixed alongside by V76/V77 (normalized type resolution during replay plus
// memory-form suspend stores) -- the while (@resume(leaf) != 1) inside mid exits normally, leaf's return
// signal travels back to mid correctly, and the 71 assertion passes.
const std = @import("std");
pub const ztask_meta = struct {
    pub const ResultType = error{OutOfMemory}!u32;
    pub const ResumeArg = struct {};
};
z_fn leaf(x: u32) error{OutOfMemory}!u32 {
    _ = @yield();
    return x * 10;
}
// NOTE: inferred error set explicitized (z_fn with inferred error set is rejected).
z_fn mid(gpa: std.mem.Allocator) error{OutOfMemory}!u32 {
    const sub = try @spawn(gpa, leaf, .{7});
    // wait for the subtask to finish
    while (sub.state == .yielded) @resume(sub, .{});
    _ = @yield();
    return (try sub.state.done) + 1;
}
pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa = gpa_state.allocator();
    const rt = try @spawn(gpa, mid, .{gpa});
    while (rt.state == .yielded) @resume(rt, .{});
    const got: u32 = try rt.state.done;
    if (got != 71) { std.debug.print("FAIL p01: got {d} want 71\n", .{got}); return error.SnapshotViolation; }
    std.debug.print("ok p01: {d}\n", .{got});
}

// [V77] Nested spawn tree: @spawn a subtask inside a z_fn body (root-cause fix).
// History: the symtab crash was closed by the V73 A-G fixes; the runtime infinite loop (the subtask
// completion
// signal was not returned) was fixed alongside by V76/V77 (normalized type resolution during replay plus
// memory-form suspend stores) -- the while (@resume(leaf) != 1) inside mid exits normally, leaf's return
// signal travels back to mid correctly, and the 71 assertion passes.
const std = @import("std");
z_fn leaf(x: u32) u32 {
    @yield();
    return x * 10;
}
z_fn mid(gpa: std.mem.Allocator) !u32 {
    const rt = try @spawn(gpa, leaf, .{7});
    // wait for the subtask to finish
    while (@resume(rt) != 1) {}
    @yield();
    return rt.result + 1;
}
pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa = gpa_state.allocator();
    const rt = try @spawn(gpa, mid, .{gpa});
    while (@resume(rt) != 1) {}
    const got: u32 = try rt.result;
    if (got != 71) { std.debug.print("FAIL p01: got {d} want 71\n", .{got}); return error.SnapshotViolation; }
    std.debug.print("ok p01: {d}\n", .{got});
}

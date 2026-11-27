// [tests-bug] The second case of the wrong-value family (the same root cause as errset-merge):
// `var x: i32 = -21; const v = x * 2; x = 5; @yield(); return v+84;`
// expected 42 but measured 94 (=5*2+84) -- `const v = x*2` (an arithmetic bin_op binding)
// is recomputed from the slot reference during cross-segment replay instead of saving a value
// snapshot, so the source x is polluted by a later write.
// Control: a pure load binding (const a = s) does save a correct value snapshot (snapshot-load-
// mid-mutation passes); the bin_op and catch-unwrap shapes miss the value slot. Family rule:
// "expression/unwrap const binding -> replay recomputes" versus "load -> value snapshot".
// A case with an upcast (narrow-type recomputation overflowing at the @yield) points the same way:
// the replay-recompute path.
// Expected end state: 42.
const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// i32 negative (-21*2=-42) across a suspend plus a source write.
// Expect: 42 (-42+84).
zfn job() u32 {
    var x: i32 = -21;
    const v = x * 2;
    x = 5;
    _ = @yield();
    return @intCast(v + 84);
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const task = try @spawn(gpa.allocator(), job, .{});
    defer task.free(gpa.allocator());
    while (task.state == .yielded) @resume(task, .{});
    const got: u32 = task.state.done;
    if (got != 42) {
        std.debug.print("FAIL neg-arith-cross: got {d} want 42\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok neg-arith-cross: {d}\n", .{got});
}

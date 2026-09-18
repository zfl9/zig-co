// [tests-bug] Replay-recompute survey A2 (confirmed): `const v=arr[0]*2; arr[0]=5;`
// -> a wrong value (elem_load combined with arithmetic also takes the recompute path -- anything
// but a pure load is recomputed).
const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// [Replay-recompute survey A2] elem_load + arithmetic: const v = arr[0]*2; arr[0] written afterwards.
// Semantics expect 2; the recompute path gives 10.
z_fn job() u32 {
    var arr: [2]u32 = .{ 1, 2 };
    const v = arr[0] * 2;
    arr[0] = 5;
    _ = @yield();
    return v;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    const got: u32 = rt.state.done;
    if (got != 2) {
        std.debug.print("FAIL replay-elem-expr: got {d} want 2\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok replay-elem-expr: {d}\n", .{got});
}

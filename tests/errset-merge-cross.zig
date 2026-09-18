// [V75] catch unwrap binding of an error-union local across a suspend (the source is written again
// after the catch).
// Mechanism: block-form const snapshot promotion -- the value enters the slot at catch execution
// time, so the user write of e=7
// does not pollute the snapshot (the root cause of the errset-merge wrong value 58 vs 42).
const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// Different error sets merged (an E1 value coerced to E2 for the return after crossing segments) plus catch.
// Expect: 42.
const E1 = error{A};
const E2 = error{B};
z_fn job() u32 {
    var e: E1!u32 = 5;
    const v = e catch 0;
    e = 7;
    _ = @yield();
    return v * 8 + 2;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    const got: u32 = rt.state.done;
    if (got != 42) {
        std.debug.print("FAIL errset-merge-cross: got {d} want 42\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok errset-merge-cross: {d}\n", .{got});
}


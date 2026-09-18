// [V75] Error-union value parameter plus a catch unwrap binding across a suspend.
// Mechanism: the catch block result enters a snapshot slot through zBlockSnapTy (inferring the type
// back from the block's break)
// -- the value is frozen at catch execution time and the replay segment reads it from the slot
// (snapshot semantics).
const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// An E1!u32 error-union value as a parameter, unwrapped across a suspend.
// Expect: 6 (5+1).
const E1 = error{A};
z_fn job(e: E1!u32) u32 {
    const v = e catch 0;
    _ = @yield();
    return v + 1;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{@as(E1!u32, 5)});
    while (rt.state == .yielded) @resume(rt, .{});
    const got: u32 = rt.state.done;
    if (got != 6) {
        std.debug.print("FAIL errunion-param-cross: got {d} want 6\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok errunion-param-cross: {d}\n", .{got});
}

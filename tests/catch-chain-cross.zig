const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// f1() catch f2() catch 0 chained (including error-path evaluation) across a suspend.
// Expect: 42 (f1 errors -> f2()=20 -> +22).
const E3 = error{C};
fn f1() E3!u32 {
    return error.C;
}
fn f2() E3!u32 {
    return 20;
}
z_fn job() u32 {
    const v: u32 = (f1() catch f2() catch 0) + 22;
    _ = @yield();
    return v;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    const got: u32 = rt.state.done;
    if (got != 42) {
        std.debug.print("FAIL catch-chain-cross: got {d} want 42\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok catch-chain-cross: {d}\n", .{got});
}

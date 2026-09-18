const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// [item 24 remainder] An error-union *value* crossing a suspension point. The shape is the one the
// graduated siblings use: a const snapshot of a var, with the var overwritten afterwards, so a
// rematerialised copy would read the new value and the analysis has to spill the snapshot instead.
// The whitelist in the spill analysis stops after .vector, so the snapshot's type (error{Bad}!u32)
// decides the answer here. Values: q == 7 while p becomes error.Bad; reading p back would give 100,
// so the assertion tells the correct answer apart from a stale re-read.
z_fn job() u32 {
    var p: error{Bad}!u32 = 7;
    const q = p;
    p = error.Bad;
    _ = @yield();
    const got = q catch 99;
    return got + 1;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    const got: u32 = rt.state.done;
    if (got != 8) {
        std.debug.print("FAIL erru-value-cross: got {d} want 8\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok erru-value-cross: {d}\n", .{got});
}

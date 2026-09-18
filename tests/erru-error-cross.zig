const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// [item 24 remainder] The error half of an error union crossing a suspension point. Its sibling
// (erru-value-cross) covers a snapshot holding the payload; this one holds the error and overwrites
// the source with a payload afterwards, so a stale re-read gives 8 while the correct answer is 99.
// Together they pin both halves of the aggregate, which is where a union-shaped slot could go wrong.
z_fn job() u32 {
    var p: error{Bad}!u32 = error.Bad;
    const q = p;
    p = 7;
    _ = @yield();
    const got = q catch 99;
    return got;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    const got: u32 = rt.state.done;
    if (got != 99) {
        std.debug.print("FAIL erru-error-cross: got {d} want 99\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok erru-error-cross: {d}\n", .{got});
}

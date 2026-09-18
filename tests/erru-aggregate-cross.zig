const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// [item 24 remainder] An error union whose payload is itself an aggregate, crossing a suspension
// point. The scalar-payload sibling (erru-value-cross) would still pass if the slot copied only the
// first word; a two-field payload makes a partial copy visible (34 correct, 99 if the error half is
// what comes back).
const Pair = struct { a: u32, b: u32 };
z_fn job() u32 {
    var p: error{Bad}!Pair = .{ .a = 3, .b = 4 };
    const q = p;
    p = error.Bad;
    _ = @yield();
    const ok = q catch return 99;
    return ok.a * 10 + ok.b;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    const got: u32 = rt.state.done;
    if (got != 34) {
        std.debug.print("FAIL erru-aggregate-cross: got {d} want 34\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok erru-aggregate-cross: {d}\n", .{got});
}

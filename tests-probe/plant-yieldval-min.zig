// plant yield值物化最小闭环：直线单挂起＋u32 ResumeArg（resume值跨挂起用）。
// 期望：PASS，RUN=0（resume(41) → v==41 → return 42）。
const std = @import("std");
pub const ztask_meta = struct { pub const ResultType = u32; pub const ResumeArg = u32; };

z_fn leaf() u32 {
    const v = @yield();
    return v + 1;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const t = try @spawn(alloc, leaf, .{});
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded,
    }
    @resume(t, 41);
    switch (t.state) {
        .done => |rv| {
            if (rv != 42) return error.BadVal;
        },
        else => return error.NotDone,
    }
}

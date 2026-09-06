// 边界 2b+：双臂最小挂起（空 head；零 demand；双 if）。
// 状态（split 冻结，A 来收）：REJECT（multi-suspend 门）。
// 目标（A）：PASS，RUN=0（v=5：yield→ret=7；v=0：yield→ret=9）。
const std = @import("std");
pub const ztask_meta = struct { pub const ResultType = u32; pub const ResumeArg = struct {}; };

z_fn leaf(v: u32) u32 {
    if (v > 0) {
        _ = @yield();
    } else {
        _ = @yield();
    }
    if (v > 0) {
        return 7;
    } else {
        return 9;
    }
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const t1 = try @spawn(alloc, leaf, .{5});
    switch (t1.state) {
        .yielded => {},
        else => return error.NotYielded1,
    }
    @resume(t1, .{});
    switch (t1.state) {
        .done => |rv| {
            if (rv != 7) return error.BadTrue;
        },
        else => return error.NotDone1,
    }
    const t2 = try @spawn(alloc, leaf, .{0});
    switch (t2.state) {
        .yielded => {},
        else => return error.NotYielded2,
    }
    @resume(t2, .{});
    switch (t2.state) {
        .done => |rv| {
            if (rv != 9) return error.BadFalse;
        },
        else => return error.NotDone2,
    }
}

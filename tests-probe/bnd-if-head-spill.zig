// 边界 2b+：head 件用 pre 值（同 chunk 直连，无槽）＋tail/suffix 跨挂起（spill）。
// 覆盖：同一 pre-def 三处用（head 直连／tail 经 R-load／suffix else直连＋R-load）＋
// tail 局部中转（u=t+1 纯 R 内前向，零 demand）。
// 状态（Slice B+ 已落地）：PASS，RUN=0（v=5：t=11，g=11→yield→(u=12) g=23，ret=34；
// v=0：t=1，直通 ret=1）。
const std = @import("std");
pub const ztask_meta = struct { pub const ResultType = u32; pub const ResumeArg = struct {}; };
var g: u32 = 0;

z_fn leaf(v: u32) u32 {
    const t = v * 2 + 1;
    if (v > 0) {
        g += t;
        _ = @yield();
        const u = t + 1;
        g += u;
    }
    return t + g;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    g = 0;
    const t1 = try @spawn(alloc, leaf, .{5});
    switch (t1.state) {
        .yielded => {},
        else => return error.NotYielded1,
    }
    @resume(t1, .{});
    switch (t1.state) {
        .done => |x| {
            if (x != 34) return error.BadSuspend;
        },
        else => return error.NotDone1,
    }
    g = 0;
    const t2 = try @spawn(alloc, leaf, .{0});
    switch (t2.state) {
        .done => |x| {
            if (x != 1) return error.BadStraight;
        },
        else => return error.NotStraight,
    }
}

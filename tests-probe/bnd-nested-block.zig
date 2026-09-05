// 边界普查 bnd-nested-block：label 块内 z_call＋break 带值，跨段 use。
// 期望（flatten 现状）：REJECT（block 进 deny-list，整函数 TODO）。
// 目标（keep-body）：PASS，RUN=0（r==2，g==11 → done payload == 13，手算待跑验）。
const std = @import("std");
pub const ztask_meta = struct { pub const ResultType = u32; pub const ResumeArg = struct {}; };
var g: u32 = 0;

z_fn leaf(v: u32) void {
    g += v;
    _ = @yield();
}
z_fn comp() u32 {
    const r = blk: {
        z_call leaf(1);
        break :blk g * 2;
    };
    z_call leaf(10);
    return r + g; // r=2, g=11 → 13
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    g = 0;
    const t = try @spawn(alloc, comp, .{});
    var k: u32 = 0;
    while (k < 2) : (k += 1) {
        switch (t.state) {
            .yielded => {},
            else => return error.NotYielded,
        }
        @resume(t, .{});
    }
    switch (t.state) {
        .done => |v| {
            if (v != 13) return error.BadRes;
        },
        else => return error.NotDone,
    }
}

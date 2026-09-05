// 边界普查 bnd-switch-yield：switch 各臂 z_call，跨段 use。
// 期望（flatten 现状）：REJECT（switch_br 进 deny-list，整函数 TODO）。
// 目标（keep-body）：PASS，RUN=0（k=1 时 done payload == 1010，手算待跑验）。
const std = @import("std");
pub const ztask_meta = struct { pub const ResultType = u32; pub const ResumeArg = struct {}; };
var g: u32 = 0;

z_fn leaf(v: u32) void {
    g += v;
    _ = @yield();
    g += 1000;
}
z_fn comp(k: u32) u32 {
    switch (k) {
        0 => z_call leaf(1),
        1 => z_call leaf(10),
        else => z_call leaf(100),
    }
    return g; // k=1: g=10→1010
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    g = 0;
    const t = try @spawn(alloc, comp, .{1});
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded,
    }
    @resume(t, .{});
    switch (t.state) {
        .done => |v| {
            if (v != 1010) return error.BadRes;
        },
        else => return error.NotDone,
    }
}

// 边界普查 bnd-for-yield：for 迭代内 z_call＋累加器跨段。
// 期望（flatten 现状）：REJECT（for/loop 进 deny-list，整函数 TODO）。
// 目标（keep-body）：PASS，RUN=0（done payload == 10，手算待跑验）。
const std = @import("std");
pub const ztask_meta = struct { pub const ResultType = u32; pub const ResumeArg = struct {}; };
var g: u32 = 0;

z_fn leaf(v: u32) void {
    g += v;
    _ = @yield();
}
z_fn comp() u32 {
    const arr = [_]u32{ 1, 2, 3 };
    var acc: u32 = 0;
    for (arr) |v| {
        z_call leaf(v);
        acc += g;
    }
    return acc; // g=1,3,6 → acc=1,4,10
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    g = 0;
    const t = try @spawn(alloc, comp, .{});
    var k: u32 = 0;
    while (k < 3) : (k += 1) {
        switch (t.state) {
            .yielded => {},
            else => return error.NotYielded,
        }
        @resume(t, .{});
    }
    switch (t.state) {
        .done => |v| {
            if (v != 10) return error.BadRes;
        },
        else => return error.NotDone,
    }
}

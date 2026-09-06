// 1b-5a 先行·loop 最小形：while 内单 z_call＋计数器跨挂起（var 帧化已验，leaf plant-loop 同构）。
// 期望：PASS，RUN=0（n=2：两次 yield 后 done(2)，g==2）。
const std = @import("std");
pub const ztask_meta = struct { pub const ResultType = u32; pub const ResumeArg = struct {}; };
var g: u32 = 0;

z_fn leaf(v: u32) void {
    g += v;
    _ = @yield();
}
z_fn comp(n: u32) u32 {
    var i: u32 = 0;
    while (i < n) : (i += 1) {
        z_call leaf(1);
    }
    return i;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    g = 0;
    const t = try @spawn(alloc, comp, .{2});
    @resume(t, .{});
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded1,
    }
    @resume(t, .{});
    switch (t.state) {
        .done => |v| {
            if (v != 2) return error.BadRes;
        },
        else => return error.NotDone,
    }
    if (g != 2) return error.BadG;
}

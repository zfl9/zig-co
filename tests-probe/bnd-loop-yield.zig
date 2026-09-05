// 边界普查 bnd-loop-yield：while 内 z_call＋计数器/累加器跨段。
// 期望（flatten 现状）：REJECT（loop＋var-alloc 跨块，整函数 TODO）。
// 目标（keep-body）：PASS，RUN=0（n=3 时 done payload == 6，手算待跑验；var i/acc 走 promotion）。
const std = @import("std");
pub const ztask_meta = struct { pub const ResultType = u32; pub const ResumeArg = struct {}; };
var g: u32 = 0;

z_fn leaf(v: u32) void {
    g += v;
    _ = @yield();
}
z_fn comp(n: u32) u32 {
    var i: u32 = 0;
    var acc: u32 = 0;
    while (i < n) : (i += 1) {
        z_call leaf(1);
        acc += g;
    }
    return acc; // n=3: g=1,2,3 → acc=6
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    g = 0;
    const t = try @spawn(alloc, comp, .{3});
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
            if (v != 6) return error.BadRes;
        },
        else => return error.NotDone,
    }
}

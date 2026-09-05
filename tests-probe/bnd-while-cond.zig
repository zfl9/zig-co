// 边界普查 bnd-while-cond：z_call 结果直接作 while 条件（循环条件位 consumer）。
// 期望（flatten 现状）：REJECT（loop＋cond_br 双 deny，整函数 TODO）。
// 目标（keep-body）：PASS，RUN=0（g: 0→10→20→30 停 → done payload == 30，手算待跑验）。
const std = @import("std");
pub const ztask_meta = struct { pub const ResultType = u32; pub const ResumeArg = struct {}; };
var g: u32 = 0;

z_fn more() bool {
    const r = g < 30;
    _ = @yield();
    return r;
}
z_fn bump() void {
    g += 10;
    _ = @yield();
}
z_fn comp() u32 {
    while (z_call more()) {
        z_call bump();
    }
    return g;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    g = 0;
    const t = try @spawn(alloc, comp, .{});
    var k: u32 = 0;
    while (k < 7) : (k += 1) {
        switch (t.state) {
            .yielded => {},
            else => return error.NotYielded,
        }
        @resume(t, .{});
    }
    switch (t.state) {
        .done => |v| {
            if (v != 30) return error.BadRes;
        },
        else => return error.NotDone,
    }
}

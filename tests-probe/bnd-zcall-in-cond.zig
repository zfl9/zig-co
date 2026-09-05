// 边界普查 bnd-zcall-in-cond：z_call 结果直接作 if 条件（consumer 在条件位）。
// 期望（flatten 现状）：REJECT（cond_br＋consumer 跨块整函数 TODO；若 Sema 层先拒，
// 同样记为边界 datum——看拒绝出自哪一层）。
// 目标（keep-body）：PASS，RUN=0（leafB(1) 返 false 走 else → g==101，手算待跑验）。
const std = @import("std");
pub const ztask_meta = struct { pub const ResultType = u32; pub const ResumeArg = struct {}; };
var g: u32 = 0;

z_fn leafB(v: u32) bool {
    g += v;
    _ = @yield();
    return (g & 1) == 0;
}
z_fn leafA(v: u32) void {
    g += v;
    _ = @yield();
}
z_fn comp() u32 {
    if (z_call leafB(1)) {
        z_call leafA(10);
    } else {
        z_call leafA(100);
    }
    return g; // g=1→false→else→g=101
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
            if (v != 101) return error.BadRes;
        },
        else => return error.NotDone,
    }
}

// 边界普查 bnd-slice-derive：局部数组派生 slice，跨 suspend 经指针读写。
// 期望（flatten 现状）：REJECT（alloc/指针/聚合跨块整函数 TODO）。
// 目标（keep-body）：PASS，RUN=0（done payload == 14：buf={2,12}，手算待跑验；buf 走 promotion）。
const std = @import("std");
pub const ztask_meta = struct { pub const ResultType = u32; pub const ResumeArg = struct {}; };

z_fn leaf(s: []u32) void {
    s[0] += 1;
    _ = @yield();
    s[1] += 10;
}
z_fn comp() u32 {
    var buf = [_]u32{ 1, 2 };
    const s = buf[0..];
    z_call leaf(s);
    return buf[0] + buf[1];
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const t = try @spawn(alloc, comp, .{});
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded,
    }
    @resume(t, .{});
    switch (t.state) {
        .done => |v| {
            if (v != 14) return error.BadRes;
        },
        else => return error.NotDone,
    }
}

// 边界普查 bnd-try-yield：try/catch（plain fallible 调用）＋ z_call 共存。
// 期望（flatten 现状）：REJECT（try/try_cold 进 deny-list，整函数 TODO）。
// 目标（keep-body）：PASS，RUN=0（v=5 时 done payload == 100，手算待跑验）。
const std = @import("std");
pub const ztask_meta = struct { pub const ResultType = u32; pub const ResumeArg = struct {}; };
var g: u32 = 0;

fn fallible(v: u32) !u32 {
    if (v == 0) return error.Zero;
    return v * 10;
}
z_fn leaf(v: u32) void {
    g += v;
    _ = @yield();
}
z_fn comp(v: u32) u32 {
    const a = fallible(v) catch 0;
    z_call leaf(a);
    return a + g; // v=5: a=50, g=50 → 100
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    g = 0;
    const t = try @spawn(alloc, comp, .{5});
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded,
    }
    @resume(t, .{});
    switch (t.state) {
        .done => |v| {
            if (v != 100) return error.BadRes;
        },
        else => return error.NotDone,
    }
}

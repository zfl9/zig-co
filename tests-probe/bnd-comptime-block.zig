// 边界普查 bnd-comptime-block：comptime 块求值＋ z_call 共存（标记须在 comptime 外）。
// 结论（2026-09-05 跑验）：PASS（comptime 块零运行时残留，手算值确认）。
const std = @import("std");
pub const ztask_meta = struct { pub const ResultType = u32; pub const ResumeArg = struct {}; };
var g: u32 = 0;

z_fn leaf(v: u32) void {
    g += v;
    _ = @yield();
}
z_fn comp() u32 {
    const k = comptime blk: {
        break :blk 7;
    };
    z_call leaf(k);
    return g + k; // 7+7=14
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    g = 0;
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

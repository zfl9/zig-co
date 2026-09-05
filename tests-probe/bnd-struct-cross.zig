// 边界普查 bnd-struct-cross：const struct 跨 z_call 存活，字段跨段读。
// 结论（2026-09-05 跑验）：PASS——const 聚合字段访问不触发跨块值边（现状直通），
// done payload == 7（手算值跑验确认）。keep-body 重写时须保持此行为（回归锚点）。
const std = @import("std");
pub const ztask_meta = struct { pub const ResultType = u32; pub const ResumeArg = struct {}; };
var g: u32 = 0;

const Pt = struct { x: u32, y: u32 };

z_fn leaf(v: u32) void {
    g += v;
    _ = @yield();
}
z_fn comp() u32 {
    const p = Pt{ .x = 3, .y = 4 };
    z_call leaf(p.x);
    return p.x + p.y;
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
            if (v != 7) return error.BadRes;
        },
        else => return error.NotDone,
    }
}

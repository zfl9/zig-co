// 边界普查 bnd-multi-spawn：同 fn spawn 两次，交叉驱动（共享全局 g 交织）。
// 结论（2026-09-05 跑验）：PASS（t1==111，t2==211，手算值确认；同 fn 多 task 交织无干扰）。
const std = @import("std");
pub const ztask_meta = struct { pub const ResultType = u32; pub const ResumeArg = struct {}; };
var g: u32 = 0;

z_fn leaf(v: u32) void {
    g += v;
    _ = @yield();
    g += 100;
}
z_fn comp(v: u32) u32 {
    z_call leaf(v);
    return g;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    g = 0;
    const t1 = try @spawn(alloc, comp, .{1});
    const t2 = try @spawn(alloc, comp, .{10});
    switch (t1.state) {
        .yielded => {},
        else => return error.NotYielded1,
    }
    switch (t2.state) {
        .yielded => {},
        else => return error.NotYielded2,
    }
    @resume(t1, .{});
    switch (t1.state) {
        .done => |v| {
            if (v != 111) return error.BadT1; // g=11+100
        },
        else => return error.NotDone1,
    }
    @resume(t2, .{});
    switch (t2.state) {
        .done => |v| {
            if (v != 211) return error.BadT2; // g=111+100
        },
        else => return error.NotDone2,
    }
}

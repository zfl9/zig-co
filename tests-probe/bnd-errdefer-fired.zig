// 边界普查 bnd-errdefer-fired：errdefer 被错误路径真实触发＋z_call 共存（体内无 suspend）。
// 结论（2026-09-05）：干净 REJECT（if-cond 进 deny，整函数 TODO）；
// 转绿（2026-09-09）：fail=false→1（g==1），fail=true→error.Boom＋g==5002。
// 期望更正 5001→5002：t2 为新任务，其 leaf(1) 重跑 g:1→2，errdefer 再 +5000；
// 5001 要求 t2 的 leaf 不执行，与任务模型矛盾（“届时跑验”从未验证，实证 t2done g=5002）。
const std = @import("std");
pub const ztask_meta = struct { pub const ResultType = anyerror!u32; pub const ResumeArg = struct {}; };
var g: u32 = 0;

z_fn leaf(v: u32) void {
    g += v;
    _ = @yield();
}
z_fn comp(fail: bool) anyerror!u32 {
    errdefer g += 5000;
    z_call leaf(1);
    if (fail) return error.Boom;
    return g;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    g = 0;
    const t1 = try @spawn(alloc, comp, .{false});
    switch (t1.state) {
        .yielded => {},
        else => return error.NotYielded1,
    }
    @resume(t1, .{});
    switch (t1.state) {
        .done => |v| {
            const x = v catch 999;
            if (x != 1) return error.BadRes;
            if (g != 1) return error.BadG1;
        },
        else => return error.NotDone1,
    }
    const t2 = try @spawn(alloc, comp, .{true});
    switch (t2.state) {
        .yielded => {},
        else => return error.NotYielded2,
    }
    @resume(t2, .{});
    switch (t2.state) {
        .done => |v| {
            if (v) |_| return error.ShouldBeErr else |e| {
                if (e != error.Boom) return error.BadErr;
            }
            if (g != 5002) return error.BadG2;
        },
        else => return error.NotDone2,
    }
}

// 边界普查 bnd-errunion-ret：z_fn 返回 error union（try＋错误返回路径）。
// 结论（2026-09-05）：Sema 侧一次通过（error-union z_fn＋ResultType 校验无拒），
// 拒点只在 pass（z_call 整函数 TODO）。keep-body 后 PASS（错误返回走 ret 改写 done 路）。
const std = @import("std");
pub const ztask_meta = struct { pub const ResultType = anyerror!u32; pub const ResumeArg = struct {}; };
var g: u32 = 0;

z_fn leaf(v: u32) void {
    g += v;
    _ = @yield();
}
z_fn comp(v: u32) anyerror!u32 {
    z_call leaf(v);
    if (v == 0) return error.Zero;
    return g;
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
            const x = v catch 999;
            if (x != 5) return error.BadRes;
        },
        else => return error.NotDone,
    }
}

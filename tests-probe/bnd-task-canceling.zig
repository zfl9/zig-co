// 边界普查 bnd-task-canceling：@task() 取指针＋读 canceling（无 cancel 驱动，两路皆 false）。
// 结论（2026-09-05）：拒点在 pass（z_task marker 跨块整函数 TODO）；
// keep-body 后 PASS（@task 作 R 头物化 def，天然覆盖；cancel 驱动路径由 canceled-final 等覆盖）。
const std = @import("std");
pub const ztask_meta = struct { pub const ResultType = u32; pub const ResumeArg = struct {}; };
var g: u32 = 0;

z_fn leaf(v: u32) void {
    g += v;
    _ = @yield();
}
z_fn comp() u32 {
    const t = @task();
    if (t.canceling) return 999;
    z_call leaf(1);
    if (t.canceling) return 888;
    return g;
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
            if (v != 1) return error.BadRes;
        },
        else => return error.NotDone,
    }
}

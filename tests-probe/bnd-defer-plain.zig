// 边界普查 bnd-defer-plain：defer 内无 suspend（纯清理）＋ z_call 共存。
// 结论（2026-09-05 跑验）：PASS——defer 内联退出路径与 flatten chunk 共存，
// done payload == 1 且 g == 10001（defer 执行，手算值跑验确认）。
// 目标（keep-body）：PASS，RUN=0（done payload == 1 且 g == 10001，defer 必须执行）。
const std = @import("std");
pub const ztask_meta = struct { pub const ResultType = u32; pub const ResumeArg = struct {}; };
var g: u32 = 0;

z_fn leaf(v: u32) void {
    g += v;
    _ = @yield();
}
z_fn comp() u32 {
    defer {
        g += 10000;
    }
    z_call leaf(1);
    return g; // 1；defer 后 g==10001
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
            if (g != 10001) return error.DeferNotRun;
        },
        else => return error.NotDone,
    }
}

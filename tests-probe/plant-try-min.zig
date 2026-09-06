// plant try槽最小形：try续延内挂起（void yield，无值跨段）。
// 期望：PASS，RUN=0（resume后g==10且done）。
const std = @import("std");
pub const ztask_meta = struct { pub const ResultType = error{Zero}!void; pub const ResumeArg = u32; };
var g: u32 = 0;

fn fallible(v: u32) !u32 {
    if (v == 0) return error.Zero;
    return v * 2;
}
z_fn leaf(v: u32) error{Zero}!void {
    const a = try fallible(v);
    _ = @yield();
    g = a;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    g = 0;
    const t = try @spawn(alloc, leaf, .{5});
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded,
    }
    @resume(t, 0);
    switch (t.state) {
        .done => {},
        else => return error.NotDone,
    }
    if (g != 10) return error.BadVal;
    // 错误路径：首入即走 try_body 错误返回→收敛 DONE（error.Zero），从不挂起。
    const t2 = try @spawn(alloc, leaf, .{0});
    switch (t2.state) {
        .done => |rv| {
            if (rv != error.Zero) return error.BadErr;
        },
        else => return error.NotDone2,
    }
}

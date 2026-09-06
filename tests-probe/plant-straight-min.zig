// plant-ok 最小闭环：直线单挂起＋零spill（全局变量，无跨挂起SSA）。
// 期望：PASS，RUN=0（g: 1 → 11；yield一次后done）。
const std = @import("std");
pub const ztask_meta = struct { pub const ResultType = void; pub const ResumeArg = struct {}; };
var g: u32 = 0;

z_fn leaf() void {
    g = g + 1;
    _ = @yield();
    g = g + 10;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    g = 0;
    const t = try @spawn(alloc, leaf, .{});
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded,
    }
    if (g != 1) return error.WrongSeg1;
    @resume(t, .{});
    switch (t.state) {
        .done => {},
        else => return error.NotDone,
    }
    if (g != 11) return error.BadVal;
}

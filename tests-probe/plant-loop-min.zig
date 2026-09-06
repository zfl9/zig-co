// plant loop体直挂最小形：while体内直接挂起，var计数器跨迭代（内存天然存活）。
// 期望：PASS，RUN=0（n=3→3次resume→done(300),g=3）。
const std = @import("std");
pub const ztask_meta = struct { pub const ResultType = u32; pub const ResumeArg = u32; };
var g: u32 = 0;

z_fn leaf(n: u32) u32 {
    var i: u32 = 0;
    while (i < n) {
        _ = @yield();
        i += 1;
    }
    g = i;
    return i * 100;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    g = 0;
    const t = try @spawn(alloc, leaf, .{3});
    // 主函数内块中 @resume 不展开（expandDrive 顶层扫描局限），此处显式三次。
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded1,
    }
    @resume(t, 0);
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded2,
    }
    @resume(t, 0);
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded3,
    }
    @resume(t, 0);
    switch (t.state) {
        .done => |rv| {
            if (rv != 300) return error.BadVal;
        },
        else => return error.NotDone,
    }
    if (g != 3) return error.BadG;
}

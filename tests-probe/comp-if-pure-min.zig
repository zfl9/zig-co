// 1b-5a 纯形：双臂各一 z_call＋尾常量 ret（无尾站／无尾纯段；g 断言臂执行）。
// 期望：PASS（c=true: leaf(1)→g=1→42；c=false: leaf(10)→g=10→42）。
// 混合形（臂站＋尾站／尾纯段）属 1b-5c，见 comp-if-dual-sites-min。
const std = @import("std");
pub const ztask_meta = struct { pub const ResultType = u32; pub const ResumeArg = struct {}; };
var g: u32 = 0;

z_fn leaf(v: u32) void {
    g += v;
    _ = @yield();
}
z_fn comp(c: bool) u32 {
    if (c) {
        z_call leaf(1);
    } else {
        z_call leaf(10);
    }
    return 42;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    g = 0;
    {
        const t = try @spawn(alloc, comp, .{true});
        switch (t.state) {
            .yielded => {},
            else => return error.NotYielded1,
        }
        @resume(t, .{});
        switch (t.state) {
            .done => |v| {
                if (v != 42) return error.BadRes1;
            },
            else => return error.NotDone1,
        }
        if (g != 1) return error.BadG1;
    }
    g = 0;
    {
        const t = try @spawn(alloc, comp, .{false});
        switch (t.state) {
            .yielded => {},
            else => return error.NotYielded2,
        }
        @resume(t, .{});
        switch (t.state) {
            .done => |v| {
                if (v != 42) return error.BadRes2;
            },
            else => return error.NotDone2,
        }
        if (g != 10) return error.BadG2;
    }
}

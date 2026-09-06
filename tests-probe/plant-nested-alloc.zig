// plant 嵌套alloc最小形：then臂内var＋同臂挂起＋跨挂起用（frame槽跨挂起存活）。
// 期望：PASS，RUN=0（k=1→resume→done(111)；k=0→直通done(101)）。
const std = @import("std");
pub const ztask_meta = struct { pub const ResultType = u32; pub const ResumeArg = u32; };

z_fn leaf(k: u32, n: u32) u32 {
    var top: u32 = 100;
    if (k > 0) {
        var x: u32 = n * 2;
        _ = @yield();
        x += 1;
        top += x;
    } else {
        top += 1;
    }
    return top;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const t = try @spawn(alloc, leaf, .{ 1, 5 });
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded,
    }
    @resume(t, 0);
    switch (t.state) {
        .done => |rv| {
            if (rv != 111) return error.BadVal;
        },
        else => return error.NotDone,
    }
    const t2 = try @spawn(alloc, leaf, .{ 0, 5 });
    switch (t2.state) {
        .done => |rv| {
            if (rv != 101) return error.BadVal2;
        },
        else => return error.NotDone2,
    }
}

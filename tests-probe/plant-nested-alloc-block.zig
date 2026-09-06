// plant 块内alloc形：标号块内var＋块内挂起＋break出值（br-operand臂内✓）。
// 期望：PASS，RUN=0（n=5→resume→done(107)）。
const std = @import("std");
pub const ztask_meta = struct { pub const ResultType = u32; pub const ResumeArg = u32; };

z_fn leaf(n: u32) u32 {
    var top: u32 = 100;
    const r = blk: {
        var y: u32 = n + 1;
        _ = @yield();
        y += 1;
        break :blk y;
    };
    top += r;
    return top;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const t = try @spawn(alloc, leaf, .{5});
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded,
    }
    @resume(t, 0);
    switch (t.state) {
        .done => |rv| {
            if (rv != 107) return error.BadVal;
        },
        else => return error.NotDone,
    }
}

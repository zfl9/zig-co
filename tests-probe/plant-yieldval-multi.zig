// plant yield值物化扩展：直线双挂起＋跨段用值（v1在seg2用；payload逐resume不同）。
// 期望：PASS，RUN=0（resume(10)→v1=10；resume(20)→v2=20；return 30）。
const std = @import("std");
pub const ztask_meta = struct { pub const ResultType = u32; pub const ResumeArg = u32; };

z_fn leaf() u32 {
    const v1 = @yield();
    const v2 = @yield();
    return v1 + v2;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const t = try @spawn(alloc, leaf, .{});
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded1,
    }
    @resume(t, 10);
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded2,
    }
    @resume(t, 20);
    switch (t.state) {
        .done => |rv| {
            if (rv != 30) return error.BadVal;
        },
        else => return error.NotDone,
    }
}

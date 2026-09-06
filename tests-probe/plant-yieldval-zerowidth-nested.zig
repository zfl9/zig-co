// plant 零位宽yield值嵌套形：if表达式臂内struct{} yield经br出臂（br-operand真用户）。
// 期望：PASS，RUN=0（k=1→resume(.{})→done(7)）。
const std = @import("std");
const U = struct {};
pub const ztask_meta = struct { pub const ResultType = u32; pub const ResumeArg = U; };

z_fn leaf(k: u32) u32 {
    const v = if (k > 0) @yield() else U{};
    _ = v;
    return 7;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const t = try @spawn(alloc, leaf, .{1});
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded,
    }
    @resume(t, U{});
    switch (t.state) {
        .done => |rv| {
            if (rv != 7) return error.BadVal;
        },
        else => return error.NotDone,
    }
}

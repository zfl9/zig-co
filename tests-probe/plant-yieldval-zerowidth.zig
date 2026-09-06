// plant 零位宽yield值形：ResumeArg=struct{} 带实际用点（return）。
// 期望：PASS，RUN=0（resume(.{})→done）。
const std = @import("std");
const U = struct {};
pub const ztask_meta = struct { pub const ResultType = U; pub const ResumeArg = U; };

z_fn leaf() U {
    const v = @yield();
    return v;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const t = try @spawn(alloc, leaf, .{});
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded,
    }
    @resume(t, U{});
    switch (t.state) {
        .done => {},
        else => return error.NotDone,
    }
}

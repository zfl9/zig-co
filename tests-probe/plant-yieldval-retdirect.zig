// plant return直引跨挂起值形：ret操作数即R区spill边（res_store须同步R-head新键）。
// 期望：PASS，RUN=0（resume(41)→done(41)）。
const std = @import("std");
pub const ztask_meta = struct { pub const ResultType = u32; pub const ResumeArg = u32; };

z_fn leaf() u32 {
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
    @resume(t, 41);
    switch (t.state) {
        .done => |rv| {
            if (rv != 41) return error.BadVal;
        },
        else => return error.NotDone,
    }
}

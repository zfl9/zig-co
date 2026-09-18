const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// A4: comptime field access @field/@hasField followed by @yield (P2)
const S = struct { x: u32, y: u32 };
z_fn worker() u32 {
    const s = S{ .x = 5, .y = 7 };
    const field = comptime "x";
    const v = @field(s, field);
    _ = @yield();
    const has = @hasField(S, "y");
    const w = if (has) s.y else 0;
    return v + w;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), worker, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state.done != 12) return error.ComptimeFieldFail;
}

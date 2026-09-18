// [R3 graduated] std.fmt.bufPrint writing into a fixed buffer across a suspend (real log construction) --
// "[7] worker status=14" = 20 characters.

const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = usize;
    pub const ResumeArg = struct {};
};

z_fn fmt_msg(v: u32, name: []const u8) usize {
    var buf: [64]u8 = undefined;
    _ = @yield();
    const n = std.fmt.bufPrint(&buf, "[{d}] {s} status={d}", .{ v, name, v * 2 }) catch return 0;
    return n.len;
}

pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa = gpa_state.allocator();
    const rt = try @spawn(gpa, fmt_msg, .{ 7, "worker" });
    while (rt.state == .yielded) @resume(rt, .{});
    // "[7] worker status=14" = 20 chars
    if (rt.state.done != 20) return error.Want20;
    std.debug.print("ok: bufPrint\n", .{});
}

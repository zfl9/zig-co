// std.fmt.bufPrint writing into a fixed buffer across a suspend (real log construction) --
// "[7] worker status=14" = 20 characters.

const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = usize;
    pub const ResumeArg = struct {};
};

zfn fmt_msg(v: u32, name: []const u8) usize {
    var buf: [64]u8 = undefined;
    _ = @yield();
    const n = std.fmt.bufPrint(&buf, "[{d}] {s} status={d}", .{ v, name, v * 2 }) catch return 0;
    return n.len;
}

pub fn main() !void {
    var gpa_state: Heap = .{};
    defer gpa_state.deinit();
    const gpa = gpa_state.allocator();
    const task = try @spawn(gpa, fmt_msg, .{ 7, "worker" });
    defer task.free(gpa);
    while (task.state == .yielded) @resume(task, .{});
    // "[7] worker status=14" = 20 chars
    if (task.state.done != 20) return error.Want20;
    std.debug.print("ok: bufPrint\n", .{});
}

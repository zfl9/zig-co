// [R3 graduated] std.fmt.bufPrint writing into a fixed buffer across a suspend (real log construction) --
// "[7] worker status=14" = 20 characters.

const std = @import("std");

z_fn fmt_msg(v: u32, name: []const u8) usize {
    var buf: [64]u8 = undefined;
    @yield();
    const n = std.fmt.bufPrint(&buf, "[{d}] {s} status={d}", .{ v, name, v * 2 }) catch return 0;
    return n.len;
}

pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa = gpa_state.allocator();
    const rt = try @spawn(gpa, fmt_msg, .{ 7, "worker" });
    while (@resume(rt) != 1) {}
    // "[7] worker status=14" = 20 chars
    if (rt.result != 20) std.debug.panic("want 20, got {d}", .{rt.result});
    std.debug.print("ok: bufPrint\n", .{});
}

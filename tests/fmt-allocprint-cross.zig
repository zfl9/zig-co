const std = @import("std");
// Format string construction across a suspend (a real async IO scenario: building a message in two segments)
z_fn leaf(v: u32) u32 { @yield(); return v; }
z_fn worker(alloc2: std.mem.Allocator, a: u32) ![]u8 {
    const mid = z_call leaf(a);
    @yield();
    const head = std.fmt.allocPrint(alloc2, "{d}-", .{mid}) catch return error.OutOfMemory;
    defer alloc2.free(head);
    return std.fmt.allocPrint(alloc2, "{s}{d}!", .{ head, mid * 2 });
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{ alloc, @as(u32, 21) });
    while (@resume(rt) != 1) {}
    const s = try rt.result;
    defer alloc.free(s);
    if (!std.mem.eql(u8, s, "21-42!")) std.debug.panic("got {s}", .{s});
}

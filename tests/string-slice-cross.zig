const std = @import("std");
z_fn which(take_first: bool) []const u8 { @yield(); return if (take_first) "alpha" else "beta"; }
z_fn worker() !u16 {
    const a = z_call which(true);
    @yield();
    const b = z_call which(false);
    if (!std.mem.eql(u8, a, "alpha")) return error.BadA;
    if (!std.mem.eql(u8, b, "beta")) return error.BadB;
    return @intCast(a.len * 10 + b.len);
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    while (@resume(rt) != 1) {}
    if (try rt.result != 54) @panic("want 54");
}

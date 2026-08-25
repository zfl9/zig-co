const std = @import("std");
var order: [4]u8 = undefined; var oi: usize = 0;
fn mark(c: u8) void { order[oi] = c; oi += 1; }
z_fn leaf() u32 { @yield(); return 5; }
z_fn worker() u32 {
    defer mark('A');
    { defer mark('B'); }
    defer mark('C');
    const v = z_call leaf();
    return v;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    while (@resume(rt) != 1) {}
    if (rt.result != 5) @panic("want 5");
    // C runs at worker end, A after C, B ran early
    if (!std.mem.eql(u8, order[0..oi], "BCA")) std.debug.panic("order={s}", .{order[0..oi]});
}

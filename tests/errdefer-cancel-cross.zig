const std = @import("std");
var cleaned: bool = false;
z_fn faily() anyerror!u32 { @yield(); return error.Boom; }
z_fn worker() anyerror!u32 {
    errdefer cleaned = true;
    const v = try z_call faily();
    return v;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    while (@resume(rt) != 1) {}
    const r = rt.result catch 0;
    if (r != 0 or !cleaned) std.debug.panic("r={any} cleaned={}", .{ r, cleaned });
}

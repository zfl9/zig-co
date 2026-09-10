// [R2 graduated] Calling a runtime std function (std.mem.indexOfScalar) inside a loop in a z_fn --
// a real scenario (processing data in a loop). It once crashed in Liveness; PASS after the fix. total=3.

const std = @import("std");
z_fn mid(buf: []const u8, n: usize) usize {
    var total: usize = 0;
    var i: usize = 0;
    while (i < n) : (i += 1) {
        total += std.mem.indexOfScalar(u8, buf, 'x') orelse 0;
    }
    return total;
}
pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa = gpa_state.allocator();
    const rt = try @spawn(gpa, mid, .{ "axbxcx", 3 });
    while (@resume(rt) != 1) {}
    std.debug.print("total={d}\n", .{rt.result});
}

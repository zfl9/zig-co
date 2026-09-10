const std = @import("std");
// A scalar switch result across a suspend plus a snapshot kept after the source variable is written.
// Expect: 23 (r=20 snapshot, n=3).

z_fn job() u32 {
    var n: u8 = 2;
    const r: u32 = switch (n) {
        1 => 10,
        2 => 20,
        else => 0,
    };
    n = 3;
    @yield();
    return r + n;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (@resume(rt) != 1) {}
    const got: u32 = rt.result;
    if (got != 23) {
        std.debug.print("FAIL switch-scalar-cross: got {d} want 23\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok switch-scalar-cross: {d}\n", .{got});
}


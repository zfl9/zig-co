const std = @import("std");
// extern struct field snapshot across a suspend plus a write (alignment and layout differ from a
// plain struct).
// Expect: 3005 (3*1000+5).
const E = extern struct { a: u32, b: u16 };
z_fn job() u32 {
    var e: E = .{ .a = 5, .b = 3 };
    const v = e.b;
    e.b = 9;
    @yield();
    return v * 1000 + e.a;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (@resume(rt) != 1) {}
    const got: u32 = rt.result;
    if (got != 3005) {
        std.debug.print("FAIL extern-struct-cross: got {d} want 3005\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok extern-struct-cross: {d}\n", .{got});
}


const std = @import("std");
// enum value parameter plus a switch constant mapping across a suspend.
// Expect: 42 (fast -> 2*21).
const Mode = enum { fast, slow };
z_fn job(m: Mode) u32 {
    const k: u32 = switch (m) {
        .fast => 2,
        .slow => 21,
    };
    @yield();
    return k * 21;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{Mode.fast});
    while (@resume(rt) != 1) {}
    const got: u32 = rt.result;
    if (got != 42) {
        std.debug.print("FAIL enum-param-cross: got {d} want 42\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok enum-param-cross: {d}\n", .{got});
}

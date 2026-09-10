const std = @import("std");
// Nested optional payload deref across a suspend (??*u32).
// Expect: 8 (7+1).

z_fn job() u32 {
    var x: u32 = 7;
    var p: ?*u32 = &x;
    const q: ??*u32 = p;
    p = null;
    @yield();
    return q.?.?.* + 1;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (@resume(rt) != 1) {}
    const got: u32 = rt.result;
    if (got != 8) {
        std.debug.print("FAIL opt-opt-ptr-cross: got {d} want 8\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok opt-opt-ptr-cross: {d}\n", .{got});
}


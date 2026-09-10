const std = @import("std");
// [Crash variant] @atomicStore across a suspend (p06 crashes on load -- the store control).
// Expect: 5 (global read after the store).
var g: u32 = 0;
z_fn job() u32 {
    @atomicStore(u32, &g, 5, .monotonic);
    @yield();
    return g;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (@resume(rt) != 1) {}
    const got: u32 = rt.result;
    if (got != 5) {
        std.debug.print("FAIL atomic-store: got {d} want 5\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok atomic-store: {d}\n", .{got});
}

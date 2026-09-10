const std = @import("std");
// Probe: the result of @call(.always_inline, pl, .{6}) across a suspend.
// Expect: the normal 42.
fn pl(x: u32) u32 { return x * 7; }
z_fn job() u32 {
    const r = @call(.always_inline, pl, .{6});
    @yield();
    return r;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (@resume(rt) != 1) {}
    const got: u32 = rt.result;
    if (got != 42) {
        std.debug.print("FAIL p13-call-mod-cross: got {d} want 42\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok p13-call-mod-cross: {d}\n", .{got});
}

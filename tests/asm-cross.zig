const std = @import("std");
// asm volatile register constraints operating on a local in the frame, across a suspend.
// Expect: 42 (21 shifted left by 1).

z_fn job() u32 {
    var x: u32 = 21;
    asm volatile ("shl $1, %[v]"
        : [v] "+r" (x),
    );
    const v = x;
    @yield();
    return v;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (@resume(rt) != 1) {}
    const got: u32 = rt.result;
    if (got != 42) {
        std.debug.print("FAIL asm-cross: got {d} want 42\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok asm-cross: {d}\n", .{got});
}

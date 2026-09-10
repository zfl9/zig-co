const std = @import("std");
// V72 graduated: @yield inside an inline for body -- multiple suspends after comptime unrolling;
// each unrolled round yields its own segment boundary and acc accumulates correctly across segments.
z_fn job() u32 {
    var acc: u32 = 0;
    inline for (0..3) |i| {
        acc += i;
        @yield();
    }
    return acc;
}
pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa = gpa_state.allocator();
    const rt = try @spawn(gpa, job, .{});
    while (@resume(rt) != 1) {}
    if (rt.result != 3) { std.debug.print("FAIL inlinefor-yield: {d}\n", .{rt.result}); return error.SnapshotViolation; }
    std.debug.print("ok inlinefor-yield: {d}\n", .{rt.result});
}

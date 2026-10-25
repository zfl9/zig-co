const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// V72 graduated: @yield inside an inline for body -- multiple suspends after comptime unrolling;
// each unrolled round yields its own segment boundary and acc accumulates correctly across segments.
z_fn job() u32 {
    var acc: u32 = 0;
    inline for (0..3) |i| {
        acc += i;
        _ = @yield();
    }
    return acc;
}
pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa = gpa_state.allocator();
    const rt = try @spawn(gpa, job, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state.done != 3) {
        std.debug.print("FAIL inlinefor-yield: {d}\n", .{rt.state.done});
        return error.SnapshotViolation;
    }
    std.debug.print("ok inlinefor-yield: {d}\n", .{rt.state.done});
}

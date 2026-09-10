// error: @yield inside defer or errdefer
// Reject specimen (narrow-reject by design, body kept as legacy master source).
const std = @import("std");
// V72 graduated: @yield inside a defer block -- under the frame mechanism the defer segment still
// resumes correctly
// (a defer suspend is safe in practice: yield on the function return path, and cleanup completes
// after resume).
z_fn job() u32 {
    defer {
        @yield();
    }
    return 5;
}
pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa = gpa_state.allocator();
    const rt = try @spawn(gpa, job, .{});
    while (@resume(rt) != 1) {}
    if (rt.result != 5) { std.debug.print("FAIL defer-yield-cross: {d}\n", .{rt.result}); return error.SnapshotViolation; }
    std.debug.print("ok defer-yield-cross: {d}\n", .{rt.result});
}

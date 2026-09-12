// Promoted from the G2 inbox: the loop body now takes a suspend per iteration (spec 1.1 wants a
// z element), so the loop itself stays the subject.
// [R2 graduated] Calling a runtime std function (std.mem.indexOfScalar) inside a loop in a z_fn --
// a real scenario (processing data in a loop). It once crashed in Liveness; PASS after the fix. total=3.

const std = @import("std");
pub const ztask_meta = struct {
    pub const ResultType = usize;
    pub const ResumeArg = struct {};
};
z_fn mid(buf: []const u8, n: usize) usize {
    var total: usize = 0;
    var i: usize = 0;
    while (i < n) : (i += 1) {
        total += std.mem.indexOfScalar(u8, buf, 'x') orelse 0;
        // Spec 1.1 wants a z element; one suspend per iteration keeps the loop itself the
        // subject (loop + runtime call inside a z_fn).
        _ = @yield();
    }
    return total;
}
pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa = gpa_state.allocator();
    const rt = try @spawn(gpa, mid, .{ "axbxcx", 3 });
    // No yield: already done if it compiles (re-driving done is UB).
    while (rt.state == .yielded) @resume(rt, .{});
    std.debug.print("total={d}\n", .{rt.state.done});
}

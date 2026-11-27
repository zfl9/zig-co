// the loop body now takes a suspend per iteration (a zfn body wants a
// z element), so the loop itself stays the subject.
// Calling a runtime std function (std.mem.indexOfScalar) inside a loop in a zfn --
// a real scenario (processing data in a loop). It once crashed in Liveness; PASS after the fix. total=3.
// The result is asserted: the pilot original only printed it.

const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = usize;
    pub const ResumeArg = struct {};
};
zfn mid(buf: []const u8, n: usize) usize {
    var total: usize = 0;
    var i: usize = 0;
    while (i < n) : (i += 1) {
        total += std.mem.indexOfScalar(u8, buf, 'x') orelse 0;
        // A zfn body wants a z element; one suspend per iteration keeps the loop itself the
        // subject (loop + runtime call inside a zfn).
        _ = @yield();
    }
    return total;
}
pub fn main() !void {
    var gpa_state: Heap = .{};
    defer gpa_state.deinit();
    const gpa = gpa_state.allocator();
    const task = try @spawn(gpa, mid, .{ "axbxcx", 3 });
    defer task.free(gpa);
    // No yield: already done if it compiles (re-driving done is UB).
    while (task.state == .yielded) @resume(task, .{});
    const got: usize = task.state.done;
    if (got != 3) {
        std.debug.print("FAIL zfn-loop-std-call: total={d} want 3\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("total={d}\n", .{got});
}

// the loop body now takes a suspend per iteration (a zfn body wants a
// z element), so the loop itself stays the subject.
// A while loop plus an ordinary function call inside a zfn (it once crashed in Liveness) --
// the fix: the loop-head pre-scan only recognizes the zcall modifier (Sema.zig), so an ordinary
// call no longer triggers
// loop-head refresh injection. sum = ordinary_fn(0..2) = 1+2+3 = 6.

const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
fn ordinary_fn(v: u32) u32 {
    return v + 1;
}
zfn mid(n: u32) u32 {
    var sum: u32 = 0;
    var i: u32 = 0;
    while (i < n) : (i += 1) {
        sum += ordinary_fn(i);
        // A zfn body wants a z element; one suspend per iteration keeps the loop itself the
        // subject (loop + ordinary call inside a zfn).
        _ = @yield();
    }
    return sum;
}
pub fn main() !void {
    var gpa_state: Heap = .{};
    defer gpa_state.deinit();
    const gpa = gpa_state.allocator();
    const task = try @spawn(gpa, mid, .{3});
    defer task.free(gpa);
    // No yield: already done if it compiles (re-driving done is UB).
    while (task.state == .yielded) @resume(task, .{});
    if (task.state.done != 6) return error.Bad;
}

// Promoted from the G2 inbox: the loop body now takes a suspend per iteration (spec 1.1 wants a
// z element), so the loop itself stays the subject.
// [R2 graduated] A while loop plus an ordinary function call inside a z_fn (it once crashed in Liveness) --
// the fix: the loop-head pre-scan only recognizes the z_call modifier (Sema.zig), so an ordinary
// call no longer triggers
// loop-head refresh injection. sum = plain(0..2) = 1+2+3 = 6.

const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
fn plain(v: u32) u32 { return v + 1; }
z_fn mid(n: u32) u32 {
    var sum: u32 = 0;
    var i: u32 = 0;
    while (i < n) : (i += 1) {
        sum += plain(i);
        // Spec 1.1 wants a z element; one suspend per iteration keeps the loop itself the
        // subject (loop + ordinary call inside a z_fn).
        _ = @yield();
    }
    return sum;
}
pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa = gpa_state.allocator();
    const rt = try @spawn(gpa, mid, .{3});
    // No yield: already done if it compiles (re-driving done is UB).
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state.done != 6) return error.Bad;
}

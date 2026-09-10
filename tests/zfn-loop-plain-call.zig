// [R2 graduated] A while loop plus an ordinary function call inside a z_fn (it once crashed in Liveness) --
// the fix: the loop-head pre-scan only recognizes the z_call modifier (Sema.zig), so an ordinary
// call no longer triggers
// loop-head refresh injection. sum = plain(0..2) = 1+2+3 = 6.

const std = @import("std");
fn plain(v: u32) u32 { return v + 1; }
z_fn mid(n: u32) u32 {
    var sum: u32 = 0;
    var i: u32 = 0;
    while (i < n) : (i += 1) {
        sum += plain(i);
    }
    return sum;
}
pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa = gpa_state.allocator();
    const rt = try @spawn(gpa, mid, .{3});
    while (@resume(rt) != 1) {}
    if (rt.result != 6) @panic("bad");
}

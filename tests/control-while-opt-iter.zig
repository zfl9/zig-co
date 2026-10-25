// A `while (it) |cur|` optional-capture loop whose iterator is the result of a z_call, so the
// capture crosses the suspend and is also written back into the loop variable; the next round's
// station argument is then a value defined in the previous segment. Expect 5 hops (0->1->2->3->4,
// then the null branch).
const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
z_fn step(v: u32) u32 {
    _ = @yield();
    return v + 1;
}
z_fn worker() u32 {
    var it: ?u32 = 0;
    var hops: u32 = 0;
    while (it) |cur| {
        hops += 1;
        it = if (cur >= 4) null else z_call step(cur);
    }
    return hops;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state.done != 5) return error.Want5;
}

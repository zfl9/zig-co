const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// M2.5 ordinary const-call result promotion: an ordinary (non-z_call) function call whose result is
// bound to a
// const and used across a suspend. AstGen does not generate an alloc for a local const (a bare call
// + validate_const),
// so it cannot use the locals/inferred-spill slot mechanism -> this was a compile reject (an x86
// genSetReg panic earlier). Since V64 scanZCallPromotions recognizes the shape (a candidate with a
// later suspend
// event), stores the result in a frame slot and reloads it at boundaries, and the replay path reads
// from the slot.
fn helper(x: u32) u32 {
    return x * 3;
}
z_fn worker() u32 {
    const a = helper(4); // 12: evaluated before the suspend -> promoted to frame slot pj=0
    _ = @yield();
    const b = helper(a + 1); // 39: evaluated after the suspend with no later event -> not promoted
    return a + b; // 51: the cross-segment read of a must go through a slot reload
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state.done != 51) return error.Want51;
}

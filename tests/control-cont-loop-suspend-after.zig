const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// cont-suffix loop plus a suspend after the loop (B3/bug#3 shape one, a simple local):
// the loop-head block's exit break points at the outer loop -- this once crashed with zirBreak null
// because a block
// with no suspend subtree was registered as a cross-segment dependency and the boundary replay left
// the label chain (fixed by zBlockHasEscapingBreak)
z_fn worker() u32 {
    var i: u32 = 0;
    while (i < 3) : (i += 1) {
        i += 0;
    }
    _ = @yield();
    return i * 10;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    // One suspension; drive exactly to completion (the original second resume re-drove).
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state.done != 30) return error.ValueMismatch;
}

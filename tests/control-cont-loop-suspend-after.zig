const std = @import("std");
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
    @yield();
    return i * 10;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    _ = @resume(rt);
    const sig = @resume(rt);
    if (sig != 1) @panic("not done");
    if (rt.result != 30) @panic("value mismatch");
}

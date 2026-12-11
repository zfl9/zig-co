// A zfn whose divergent arm is `@trap()`. The lowered main body carries the native `trap` as one
// of its terminators, and the pass places the next arm's `z_label` behind it; an upstream-style
// stop at the terminator would leave that label block unterminated (a broken module, not a
// rejection). The branch is never taken, so the case pins the follower without aborting the run.
// Coverage: the `trap` consult in `genBody`'s terminator rule on a lowered main body.
const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
zfn guarded(x: u32) u32 {
    @yield();
    if (x == 0) @trap();
    return x + 1;
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const a = heap.allocator();
    const t = try @spawn(a, guarded, .{@as(u32, 7)});
    defer t.free(a);
    while (t.state == .yielded) @resume(t, {});
    if (t.state.done != 8) return error.Want8;
}

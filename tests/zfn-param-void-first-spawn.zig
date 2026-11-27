// `void` is the sharpest single-valued parameter: it has no representation at all, so writing it
// into a frame is not merely redundant but illegal AIR.
// Coverage: the `@spawn` frame prologue skips the slot instead of emitting a zero-width store, and
// the u32 behind it keeps slot 0.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn headVoid(v: void, x: u32) u32 {
    @yield();
    _ = v;
    return x + 1;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const a = heap.allocator();
    const t = try @spawn(a, headVoid, .{ {}, 10 });
    defer t.free(a);
    while (t.state == .yielded) @resume(t, {});
    if (t.state.done != 11) return error.Want11;
}

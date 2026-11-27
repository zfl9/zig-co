// `[0]u8` has exactly one possible value, so it is a single-valued parameter and takes no frame
// slot. It is the zero-width aggregate case: the value is representable (unlike `void`) but still
// has nothing to store, so only the slot mapping can go wrong here.
// Coverage: the u32 behind the empty array keeps slot 0.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

const ZeroArray = [0]u8;

zfn headArray(a: ZeroArray, x: u32) u32 {
    @yield();
    _ = a;
    return x + 1;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const a = heap.allocator();
    const t = try @spawn(a, headArray, .{ ZeroArray{}, 10 });
    defer t.free(a);
    while (t.state == .yielded) @resume(t, {});
    if (t.state.done != 11) return error.Want11;
}

// An `anytype` parameter deduced as a single-valued type: the instance's parameter type is the
// argument type, so the slot rule must follow the deduction instead of the declared spelling.
// Coverage: the deduced empty struct takes no slot and the u32 behind it keeps slot 0.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

const Empty = struct {};

zfn headAny(a: anytype, x: u32) u32 {
    @yield();
    _ = a;
    return x + 1;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const a = heap.allocator();
    const t = try @spawn(a, headAny, .{ Empty{}, 10 });
    defer t.free(a);
    while (t.state == .yielded) @resume(t, {});
    if (t.state.done != 11) return error.Want11;
}

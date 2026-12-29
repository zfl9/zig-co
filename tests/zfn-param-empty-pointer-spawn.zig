// A pointer parameter behind a single-valued parameter is stored and reloaded at its own slot,
// and its pointee is read after the resume. Expect 77.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

const Empty = struct {};

zfn deref(e: Empty, p: *u32) u32 {
    @yield();
    _ = e;
    return p.*;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const a = heap.allocator();
    var value: u32 = 77;
    const t = try @spawn(a, deref, .{ Empty{}, &value });
    defer t.free(a);
    while (t.state == .yielded) @resume(t, {});
    if (t.state.done != 77) return error.Want77;
}

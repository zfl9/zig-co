// Root compositor zfn writes `.a` through ret_ptr before its zcall child suspends; the next
// @resume stores nonzero ResumeArg into state.resuming payload, which shares the state-union
// payload bytes with state.done. The callee frame result slot plus terminal ret_load copy keeps
// `.a`. Expect Pair{11, 9}.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

const Pair = struct { a: u32, b: u32 };

pub const ZContext = struct {
    pub const Result = Pair;
    pub const ResumeArg = u32;
};

zfn child() u32 {
    _ = @yield();
    return 9;
}

zfn worker() Pair {
    return .{ .a = 11, .b = zcall child() };
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const t = try @spawn(alloc, worker, .{});
    defer t.free(alloc);
    if (t.state != .yielded) return error.NotYielded;
    @resume(t, 22);
    if (t.state != .done) return error.NotDone;
    if (t.state.done.a != 11) @panic("state.done.a was overwritten by state.resuming payload");
    if (t.state.done.b != 9) @panic("state.done.b mismatch");
}

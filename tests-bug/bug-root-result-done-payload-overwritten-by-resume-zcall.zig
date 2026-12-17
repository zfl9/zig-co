// Booked bug: root compositor zfn writes `.a` through ret_ptr into state.done payload before its
// zcall child suspends; the next @resume stores nonzero ResumeArg into state.resuming payload,
// which shares the state-union payload bytes with state.done and clobbers `.a`. Expected
// Pair{11, 9}; the result comes back as Pair{22, 9}.
//
// Repair route: ret_ptr-derived result location crosses the zcall suspension, so it must use a
// callee frame result slot and terminal ret_load copy. Then this case promotes to tests/.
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

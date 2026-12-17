// Booked bug: root leaf zfn partial result write into state.done payload is overwritten by the
// next resume's nonzero ResumeArg stored into the shared state-union payload bytes. Expected
// Pair{11, 22}; the early `.a` write is clobbered to 22 by the `@resume(t, 22)` store into
// `.resuming`, yielding Pair{22, 22}.
//
// Repair route: the ret_ptr-derived result location crosses `@yield`, so the result location must
// live in the callee frame and be copied to the hidden result pointer at terminal ret_load. Then
// this case promotes to tests/.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

const Pair = struct { a: u32, b: u32 };

pub const ZContext = struct {
    pub const Result = Pair;
    pub const ResumeArg = u32;
};

zfn worker() Pair {
    return .{ .a = 11, .b = @yield() };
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
    if (t.state.done.b != 22) @panic("state.done.b mismatch");
}

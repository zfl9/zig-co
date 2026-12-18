// Root leaf zfn partial result write into state.done payload across a yield: the ret_ptr result
// location crosses `@yield`, so it lives in the callee frame slot and is copied to the hidden
// result pointer at terminal ret_load. The next resume's nonzero ResumeArg stored into the shared
// state-union payload must not clobber `.a`. Expect Pair{11, 22}.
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

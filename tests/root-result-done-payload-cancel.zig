// Root zfn cancellation after a partial result write and suspension with a nonzero-width
// ResumeArg: @cancel resumes through the `.resuming` payload and the terminal sequence must map
// done-with-canceling to `.canceled`; no partial result is advertised as a completed done state.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

const Pair = struct { a: u32, b: u32 };

pub const ZContext = struct {
    pub const Result = Pair;
    pub const ResumeArg = u32;
};

zfn worker() Pair {
    return .{ .a = 11, .b = blk: {
        _ = @yield();
        break :blk 22;
    } };
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const t = try @spawn(alloc, worker, .{});
    defer t.free(alloc);
    if (t.state != .yielded) return error.NotYielded;
    @cancel(t, 99);
    if (t.state != .canceled) return error.NotCanceled;
}

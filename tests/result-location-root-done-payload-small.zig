// A one-byte ResumeArg overlaps only the low byte of `state.done` payload's first u64 field, so
// this pins the partial (not whole-word) overlap: the result-location frame slot plus terminal
// copy keeps Big{0x1122334455667788, 43} intact against `@resume(t, 42)` into `.resuming`.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

const Big = struct { a: u64, b: u64 };

pub const ZContext = struct {
    pub const Result = Big;
    pub const ResumeArg = u8;
};

zfn worker() Big {
    return .{ .a = 0x1122334455667788, .b = blk: {
        const v = @yield();
        break :blk @as(u64, v) + 1;
    } };
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const t = try @spawn(alloc, worker, .{});
    defer t.free(alloc);
    if (t.state != .yielded) return error.NotYielded;
    @resume(t, 42);
    if (t.state != .done) return error.NotDone;
    if (t.state.done.a != 0x1122334455667788) @panic("state.done.a low byte was overwritten by state.resuming payload");
    if (t.state.done.b != 43) @panic("state.done.b mismatch");
}

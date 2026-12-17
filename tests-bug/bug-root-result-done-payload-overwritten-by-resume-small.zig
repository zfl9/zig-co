// Booked bug: a one-byte ResumeArg overlaps only the low byte of `state.done` payload's first
// u64 field, so the state-union payload corruption is partial rather than whole-word. Expected
// Big{0x1122334455667788, 43}; the low byte of `.a` becomes 0x2a from the `@resume(t, 42)` store
// into `.resuming`.
//
// Repair route: same conditional callee result-location frame slot plus terminal copy as the
// other root state.done/state.resuming overlap exhibits; promote to tests/ once fixed.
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

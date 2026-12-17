// Two `.stack` call-result sites with different result types share one entry-zone alloca whose
// size/alignment take the independent maxima (8 bytes, align 8). Each site passes its own typed
// pointer; the values are consumed before the next suspension so both sites stay `.stack`.
// Expect: 42.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn small(v: u32) u16 {
    @yield();
    return @intCast(v);
}

zfn large(v: u32) u64 {
    @yield();
    return @as(u64, v) * 7;
}

zfn worker() u32 {
    var acc: u32 = 0;
    acc +%= @as(u32, zcall small(7));
    acc +%= @intCast(zcall large(5));
    return acc;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const t = try @spawn(heap.allocator(), worker, .{});
    defer t.free(heap.allocator());
    while (t.state == .yielded) @resume(t, {});
    if (t.state != .done) return error.NotDone;
    if (t.state.done != 42) return error.BadResult;
}

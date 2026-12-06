// An atomic access after a suspension still has to hit the storage the declaring segment produced,
// so the local moves into the frame. The pointer operand is a synchronous access, not a
// publication, and narrowing it to `access` keeps the segment question in force.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn atomic_across() u32 {
    var cell: u32 = 5;
    @yield();
    _ = @atomicRmw(u32, &cell, .Add, 1, .monotonic);
    return @atomicLoad(u32, &cell, .monotonic);
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const t = try @spawn(alloc, atomic_across, .{});
    defer t.free(alloc);
    while (t.state == .yielded) @resume(t, {});
    switch (t.state) {
        .done => |value| if (value != 6) @panic("atomic cross-segment"),
        else => @panic("task did not finish"),
    }
}

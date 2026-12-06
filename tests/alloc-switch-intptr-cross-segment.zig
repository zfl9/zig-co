// The key is derived in the declaring segment and read again after a suspension, so the bits have
// to come from the storage that segment produced: the observation crosses, and the local moves
// into the frame.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn dispatch_across() u32 {
    var cell: u32 = 7;
    const key = @intFromPtr(&cell);
    @yield();
    return switch (key) {
        0 => 1,
        else => 2,
    };
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const t = try @spawn(alloc, dispatch_across, .{});
    defer t.free(alloc);
    while (t.state == .yielded) @resume(t, {});
    switch (t.state) {
        .done => |value| if (value != 2) @panic("switch key cross-segment"),
        else => @panic("task did not finish"),
    }
}

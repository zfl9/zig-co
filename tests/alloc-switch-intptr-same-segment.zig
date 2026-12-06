// A switch on an integer key derived from a local's address reads the address bits to pick a
// prong: nothing is published and no storage behind the address is touched, so the local stays on
// the stack.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn dispatch_key() u32 {
    @yield();
    var cell: u32 = 7;
    const key = @intFromPtr(&cell);
    const picked: u32 = switch (key) {
        0 => 1,
        else => 2,
    };
    return picked + cell;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const t = try @spawn(alloc, dispatch_key, .{});
    defer t.free(alloc);
    while (t.state == .yielded) @resume(t, {});
    switch (t.state) {
        .done => |value| if (value != 9) @panic("switch key same-segment"),
        else => @panic("task did not finish"),
    }
}

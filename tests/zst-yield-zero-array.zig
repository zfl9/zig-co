// Zero-sized ResumeArg that is [0]u8, read through its length after the yield. Expect: 23.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = [0]u8;
};

zfn worker() u32 {
    const a = @yield();
    return 23 + @as(u32, @intCast(a.len));
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const a = heap.allocator();
    const t = try @spawn(a, worker, .{});
    defer t.free(a);
    while (t.state == .yielded) @resume(t, .{});
    switch (t.state) {
        .done => |v| if (v != 23) return error.BadResult,
        else => return error.NotDone,
    }
}

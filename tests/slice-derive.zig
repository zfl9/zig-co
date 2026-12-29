// A slice derived from a local array and read/written through a pointer across a suspend.
// Expect 14 with buf = {2, 12}.
const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn leaf(s: []u32) void {
    s[0] += 1;
    @yield();
    s[1] += 10;
}
zfn compositor() u32 {
    var buf = [_]u32{ 1, 2 };
    const s = buf[0..];
    zcall leaf(s);
    return buf[0] + buf[1];
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const t = try @spawn(alloc, compositor, .{});
    defer settle_and_free(t, alloc);
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded,
    }
    @resume(t, {});
    switch (t.state) {
        .done => |v| {
            if (v != 14) return error.BadRes;
        },
        else => return error.NotDone,
    }
}

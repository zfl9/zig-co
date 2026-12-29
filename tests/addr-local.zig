// A local's address passed through a pointer argument and read/written across a suspend: the
// local stays addressable in its frame slot, so 5 + 1 + 10 = 16.
const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn leaf(p: *u32) void {
    p.* += 1;
    @yield();
    p.* += 10;
}
zfn compositor() u32 {
    var x: u32 = 5;
    zcall leaf(&x);
    return x;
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
            if (v != 16) return error.BadRes;
        },
        else => return error.NotDone,
    }
}

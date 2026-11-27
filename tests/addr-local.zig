// Boundary survey bnd-addr-local: &var as a pointer argument, read and written across the suspend
// (a live promotion case).
// The pointer now rides the frame: the flat path redirects the local's address to its frame slot,
// including the copy a call argument carries, so the suspended half reads what the first half
// wrote. RUN=0 (done payload == 16: 5+1+10, hand-computed).
const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

zfn leaf(p: *u32) void {
    p.* += 1;
    _ = @yield();
    p.* += 10;
}
zfn comp() u32 {
    var x: u32 = 5;
    zcall leaf(&x);
    return x;
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const t = try @spawn(alloc, comp, .{});
    defer settle_and_free(t, alloc);
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded,
    }
    @resume(t, .{});
    switch (t.state) {
        .done => |v| {
            if (v != 16) return error.BadRes;
        },
        else => return error.NotDone,
    }
}

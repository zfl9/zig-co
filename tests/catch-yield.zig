// catch-handler suspend shape: a suspend inside the error handler block, then break a value
// out (degrades to a conditional arm, an existing path).
// Expect: PASS, RUN=0 (v=0 -> handler suspends -> resume -> a=99 -> 100).
const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = u32;
};

fn fallible(v: u32) !u32 {
    if (v == 0) return error.Zero;
    return v * 2;
}
zfn leaf(v: u32) u32 {
    const a = fallible(v) catch blk: {
        _ = @yield();
        break :blk 99;
    };
    return a + 1;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const t = try @spawn(alloc, leaf, .{0});
    defer settle_and_free(t, alloc);
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded,
    }
    @resume(t, 0);
    switch (t.state) {
        .done => |rv| {
            if (rv != 100) return error.BadVal;
        },
        else => return error.NotDone,
    }
}

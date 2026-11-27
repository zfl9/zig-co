// in-block alloc shape: a var inside a label block plus an in-block suspend plus a break with
// a value (br operand inside the arm, correct).
// Expect: PASS, RUN=0 (n=5 -> resume -> done(107)).
const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = u32;
};

zfn leaf(n: u32) u32 {
    var top: u32 = 100;
    const r = blk: {
        var y: u32 = n + 1;
        _ = @yield();
        y += 1;
        break :blk y;
    };
    top += r;
    return top;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const t = try @spawn(alloc, leaf, .{5});
    defer settle_and_free(t, alloc);
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded,
    }
    @resume(t, 0);
    switch (t.state) {
        .done => |rv| {
            if (rv != 107) return error.BadVal;
        },
        else => return error.NotDone,
    }
}

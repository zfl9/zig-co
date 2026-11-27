// yield value materialization, nested var shape: `v = @yield()` inside an arm stores into a
// memory var, read outside the block.
// Expect: PASS, RUN=0 (resume(41) -> v==41 -> return 46).
// Semantics: a non-suspended path reading the undefined initial value is the user's own semantics,
// nothing new; the store is in the arm's R region.
const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = u32;
};

zfn leaf(n: u32) u32 {
    var v: u32 = 0;
    if (n > 0) {
        v = @yield();
    }
    return v + n;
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
    @resume(t, 41);
    switch (t.state) {
        .done => |rv| {
            if (rv != 46) return error.BadVal;
        },
        else => return error.NotDone,
    }
}

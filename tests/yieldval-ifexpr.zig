// yield value materialization, if-expression shape: a yield value in an arm travels out
// through a br operand, used outside the container result block.
// Expect: PASS, RUN=0 (resume(41) -> v==41 -> return 42).
// Structure: the br use point is inside the arm (R region, correct); the outside use is the
// container result (an ordinary scalar spill, correct), so no garbage can be read.
const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = u32;
};

zfn leaf(n: u32) u32 {
    const v = if (n > 0) @yield() else 0;
    return v + 1;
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
            if (rv != 42) return error.BadVal;
        },
        else => return error.NotDone,
    }
}

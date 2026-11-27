// yield value materialization extended: two straight-line suspends plus a value used across
// segments (v1 used in seg2; a different payload per resume).
// Expect: PASS, RUN=0 (resume(10) -> v1=10; resume(20) -> v2=20; return 30).
const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = u32;
};

zfn leaf() u32 {
    const v1 = @yield();
    const v2 = @yield();
    return v1 + v2;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const t = try @spawn(alloc, leaf, .{});
    defer settle_and_free(t, alloc);
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded1,
    }
    @resume(t, 10);
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded2,
    }
    @resume(t, 20);
    switch (t.state) {
        .done => |rv| {
            if (rv != 30) return error.BadVal;
        },
        else => return error.NotDone,
    }
}

// loop-body true direct suspend shape: a suspend directly inside while(true) (no conditional
// wrapper; lands in the loop_body slot).
// Expect: PASS, RUN=0 (n=3 -> 3 resumes -> done(300)).
const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = u32;
};

zfn leaf(n: u32) u32 {
    var i: u32 = 0;
    while (true) {
        if (i >= n) break;
        _ = @yield();
        i += 1;
    }
    return i * 100;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const t = try @spawn(alloc, leaf, .{3});
    defer settle_and_free(t, alloc);
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded1,
    }
    @resume(t, 0);
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded2,
    }
    @resume(t, 0);
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded3,
    }
    @resume(t, 0);
    switch (t.state) {
        .done => |rv| {
            if (rv != 300) return error.BadVal;
        },
        else => return error.NotDone,
    }
}

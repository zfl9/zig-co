// minimal loop-body direct suspend: a suspend directly inside the while body, with a var
// counter across iterations (memory naturally survives).
// Expect: PASS, RUN=0 (n=3 -> 3 resumes -> done(300), g=3).
const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = u32;
};
var g: u32 = 0;

zfn leaf(n: u32) u32 {
    var i: u32 = 0;
    while (i < n) {
        _ = @yield();
        i += 1;
    }
    g = i;
    return i * 100;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    g = 0;
    const t = try @spawn(alloc, leaf, .{3});
    defer settle_and_free(t, alloc);
    // A block-level @resume inside main does not expand (the TaskDrive.expand top-level scan
    // limitation); three explicit calls here.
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
    if (g != 3) return error.BadG;
}

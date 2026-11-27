// loop-body value shape: an accumulator over yield values inside while(true) (a different
// payload per resume, carried across iterations by the frame).
// Expect: PASS, RUN=0 (10+20+30=60).
const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = u32;
};

zfn leaf(n: u32) u32 {
    var i: u32 = 0;
    var acc: u32 = 0;
    while (true) {
        if (i >= n) break;
        const v = @yield();
        acc += v;
        i += 1;
    }
    return acc;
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
    @resume(t, 10);
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded2,
    }
    @resume(t, 20);
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded3,
    }
    @resume(t, 30);
    switch (t.state) {
        .done => |rv| {
            if (rv != 60) return error.BadVal;
        },
        else => return error.NotDone,
    }
}

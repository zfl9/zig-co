// in-loop ret shape: an early exit inside an arm of the while body (ret with loopdepth>0
// converges to DONE).
// Expect: PASS, RUN=0 (k=0 -> straight to done(999), no suspend; k=1 -> 2 resumes -> done(200)).
const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = u32;
};

zfn leaf(k: u32, n: u32) u32 {
    var i: u32 = 0;
    while (i < n) {
        if (k == 0) return 999;
        _ = @yield();
        i += 1;
    }
    return i * 100;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const t0 = try @spawn(alloc, leaf, .{ 0, 3 });
    defer settle_and_free(t0, alloc);
    switch (t0.state) {
        .done => |rv| {
            if (rv != 999) return error.BadVal0;
        },
        else => return error.NotDone0,
    }
    const t = try @spawn(alloc, leaf, .{ 1, 2 });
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
        .done => |rv| {
            if (rv != 200) return error.BadVal;
        },
        else => return error.NotDone,
    }
}

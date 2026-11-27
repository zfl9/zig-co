// Boundary 2c-min: @yield inside a while loop body (a leaf-side loop suspend, minimal zero-spill shape).
// Expect (status quo): REJECT (loop-lowering-nyi).
// Target (A3-loop-min): PASS, RUN=0 (n=3: done after 3 yields, rv==3).
const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

zfn leaf(n: u32) u32 {
    var i: u32 = 0;
    while (i < n) : (i += 1) {
        _ = @yield();
    }
    return i; // n=3: i==3 after 3 yields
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
    @resume(t, .{});
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded2,
    }
    @resume(t, .{});
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded3,
    }
    @resume(t, .{});
    switch (t.state) {
        .done => |rv| {
            if (rv != 3) return error.BadVal;
        },
        else => return error.NotDone,
    }
}

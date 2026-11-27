// switch-else suspend shape: a suspend inside the else arm (a void yield), with the case
// passing through.
// Expect: PASS, RUN=0 (k=9 -> suspend -> resume -> done(101), g=100; k=1 -> straight to done(11), g=10).
const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = u32;
};
var g: u32 = 0;

zfn leaf(k: u32) u32 {
    switch (k) {
        1 => {
            g = 10;
        },
        else => {
            _ = @yield();
            g = 100;
        },
    }
    return g + 1;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    g = 0;
    const t = try @spawn(alloc, leaf, .{9});
    defer settle_and_free(t, alloc);
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded,
    }
    @resume(t, 0);
    switch (t.state) {
        .done => |rv| {
            if (rv != 101) return error.BadVal;
        },
        else => return error.NotDone,
    }
    if (g != 100) return error.BadG;
    const t2 = try @spawn(alloc, leaf, .{1});
    defer settle_and_free(t2, alloc);
    switch (t2.state) {
        .done => |rv| {
            if (rv != 11) return error.BadVal2;
        },
        else => return error.NotDone2,
    }
    if (g != 10) return error.ValueMismatch;
}

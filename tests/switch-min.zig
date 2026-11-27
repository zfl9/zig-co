// minimal switch slot shape: a suspend inside a single case (a void yield), with the else
// passing through.
// Expect: PASS, RUN=0 (k=1 -> suspend -> resume -> done(11), g=10; k=2 -> straight to done(21), g=20).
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
            _ = @yield();
            g = 10;
        },
        else => {
            g = 20;
        },
    }
    return g + 1;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    g = 0;
    const t = try @spawn(alloc, leaf, .{1});
    defer settle_and_free(t, alloc);
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded,
    }
    @resume(t, 0);
    switch (t.state) {
        .done => |rv| {
            if (rv != 11) return error.BadVal;
        },
        else => return error.NotDone,
    }
    if (g != 10) return error.BadG;
    const t2 = try @spawn(alloc, leaf, .{2});
    defer settle_and_free(t2, alloc);
    switch (t2.state) {
        .done => |rv| {
            if (rv != 21) return error.BadVal2;
        },
        else => return error.NotDone2,
    }
    if (g != 20) return error.ValueMismatch;
}

// switch two-arm suspend shape: one suspend point in each of two case arms (a second splice
// on the same owner; the rebuild must not cross-wire).
// Expect: PASS, RUN=0 (k=1 -> 11; k=2 -> 21; k=3 -> straight 31).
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
        2 => {
            _ = @yield();
            g = 20;
        },
        else => {
            g = 30;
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
        .yielded => {},
        else => return error.NotYielded2,
    }
    @resume(t2, 0);
    switch (t2.state) {
        .done => |rv| {
            if (rv != 21) return error.BadVal2;
        },
        else => return error.NotDone2,
    }
    if (g != 20) return error.ValueMismatch;
    const t3 = try @spawn(alloc, leaf, .{3});
    defer settle_and_free(t3, alloc);
    switch (t3.state) {
        .done => |rv| {
            if (rv != 31) return error.BadVal3;
        },
        else => return error.NotDone3,
    }
    if (g != 30) return error.ValueMismatch;
}

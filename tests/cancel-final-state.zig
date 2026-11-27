// .canceled terminal translation: a single-yield leaf; one @cancel drive finishes it -> drive done plus
// canceling=true -> state=.canceled (user semantics 2026-09-05).
// Control: the same leaf resumed without cancel -> .done (the natural completion path, see l2c-resume-min).
// Expect: link succeeds, RUN=0.
const std = @import("std");
const settleAndFree = @import("lib/task.zig").settleAndFree;
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    pub const ResumeArg = struct {};
};

var g: u32 = 0;

zfn leaf() void {
    g = 1;
    _ = @yield();
    g = 2;
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const t = try @spawn(gpa.allocator(), leaf, .{});
    defer settleAndFree(t, gpa.allocator());
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded,
    }
    if (g != 1) return error.WrongSeg;
    @cancel(t, .{});
    if (!t.canceling) return error.NotCanceling;
    switch (t.state) {
        .canceled => {},
        else => return error.NotCanceled,
    }
    if (g != 2) return error.WrongSeg2; // the leaf tail segment ran (driven), but the end state is canceled
}

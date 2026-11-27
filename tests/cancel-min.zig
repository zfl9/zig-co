// Minimal cancel: void R plus an empty ResumeArg; a two-yield leaf.
// the cancel drives to the next suspend point and sets canceling; a second cancel skips the drive
// and stays yielded
// (a re-drive would finish it and go terminal -- observable distinction, cancel idempotence); a
// final resume wraps up:
// drive done plus canceling=true -> terminal .canceled (user semantics: @resume checks canceling).
// Expect: link succeeds, RUN=0.
const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    pub const ResumeArg = struct {};
};

zfn leaf() void {
    _ = @yield();
    _ = @yield();
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const t = try @spawn(alloc, leaf, .{});
    defer settle_and_free(t, alloc);
    @cancel(t, .{});
    if (!t.canceling) return error.NotCanceling;
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded,
    }
    @cancel(t, .{});
    if (!t.canceling) return error.NotCanceling2;
    switch (t.state) {
        .yielded => {},
        else => return error.DroveAgain,
    }
    @resume(t, .{});
    switch (t.state) {
        .canceled => {},
        else => return error.NotCanceled,
    }
}

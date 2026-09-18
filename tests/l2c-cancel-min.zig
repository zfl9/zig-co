// L2c minimal cancel: void R plus an empty ResumeArg; a two-yield leaf.
// the cancel drives to the next suspend point and sets canceling; a second cancel skips the drive
// and stays yielded
// (a re-drive would finish it and go terminal -- observable distinction, spec 5.5 idempotence); a
// final resume wraps up:
// actor done plus canceling=true -> terminal .canceled (user semantics: @resume checks canceling).
// Expect: link succeeds, RUN=0.
const std = @import("std");

pub const ztask_traits = struct {
    pub const ResumeArg = struct {};
};

z_fn leaf() void {
    _ = @yield();
    _ = @yield();
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const t = try @spawn(gpa.allocator(), leaf, .{});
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

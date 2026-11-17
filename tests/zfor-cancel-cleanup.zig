// Cancellation while `next` is suspended: the condition site's cancel cleanup runs the live
// plain defer -- here a block-scoped `defer it.deinit()`, which reads the local iterator's
// address -- exactly once. The delivered `?T` is never observed: no body, no else, and no further
// `next` call.
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

var g_calls: u32 = 0;
var g_body: u32 = 0;
var g_cleanups: u32 = 0;

const Resource = struct {
    left: u32,

    zfn next(self: *Resource) ?u32 {
        g_calls += 1;
        _ = @yield();
        if (self.left == 0) return null;
        self.left -= 1;
        return self.left;
    }

    fn deinit(self: *Resource) void {
        _ = self;
        g_cleanups += 1;
    }
};

zfn worker() u32 {
    var total: u32 = 0;
    {
        var it = Resource{ .left = 3 };
        // Live plain defer at the loop header: the `zfor` condition site owns it as cancel
        // cleanup, so the cancellation path runs this clone instead of the lexical exit.
        defer it.deinit();
        zfor (&it) |value| {
            g_body += 1;
            total += value;
        }
    }
    return total;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    defer _ = gpa.deinit();
    const alloc = gpa.allocator();

    const normal = try @spawn(alloc, worker, .{});
    while (normal.state == .yielded) @resume(normal, .{});
    if (normal.state.done != 2 + 1 + 0) return error.WrongSum;
    if (g_cleanups != 1) return error.CleanupNotRunOnDone;
    if (g_body != 3) return error.WrongBodyRuns;
    normal.free(alloc);

    g_calls = 0;
    g_body = 0;
    g_cleanups = 0;
    const canceled = try @spawn(alloc, worker, .{});
    switch (canceled.state) {
        // The first drive already suspended inside `next`, before any payload was delivered.
        .yielded => {},
        else => return error.WantYielded,
    }
    @cancel(canceled, .{});
    while (canceled.state == .yielded) @resume(canceled, .{});
    switch (canceled.state) {
        .canceled => {},
        else => return error.WantCanceled,
    }
    if (g_cleanups != 1) return error.CleanupNotRunOnCancel;
    if (g_body != 0) return error.BodyRanAfterCancel;
    if (g_calls != 1) return error.NextCalledAfterCancel;
    canceled.free(alloc);
}

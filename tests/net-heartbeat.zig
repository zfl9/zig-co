// Real scenario: a periodic heartbeat task -- a background task sends a heartbeat each round
// (incrementing a global across a suspend);
// the main loop sets g_stop at a given round, and the heartbeat task observes the flag at its next
// @yield and exits gracefully.
// Coverage: a suspend inside a while loop, a global variable read/written across a suspend, and
// cooperative termination via a flag.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    pub const Result = void;
    pub const ResumeArg = struct {};
};

var g_beats: u32 = 0;
var g_stop: bool = false;

zfn heartbeat() void {
    while (!g_stop) {
        g_beats += 1; // send one heartbeat
        _ = @yield();
    }
    // observes stop -> exits gracefully
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const task = try @spawn(alloc, heartbeat, .{});
    defer task.free(alloc);
    var round: u32 = 0;
    while (task.state == .yielded) {
        round += 1;
        if (round > 100) return error.Stuck;
        @resume(task, .{});
        if (round == 5) g_stop = true; // notify stop at round 5
    }
    // Timing: g_stop is set only after round 5's resume returns -> the loop condition inside that
    // resume is still false
    // (it skips another heartbeat, 6 in total); round 6's resume observes
    // g_stop and exits.
    if (g_beats != 6) return error.BeatsWant6;
    if (round != 6) return error.RoundsWant6;
}

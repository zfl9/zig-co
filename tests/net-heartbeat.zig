// Real scenario: a periodic heartbeat task -- a background task sends a heartbeat each round
// (incrementing a global across a suspend);
// the main loop sets g_stop at a given round, and the heartbeat task observes the flag at its next
// @yield and exits gracefully.
// Coverage: a suspend inside a while loop, a global variable read/written across a suspend, and
// cooperative termination via a flag.
const std = @import("std");

var g_beats: u32 = 0;
var g_stop: bool = false;

z_fn heartbeat() void {
    while (!g_stop) {
        g_beats += 1; // send one heartbeat
        @yield();
    }
    // observes stop -> exits gracefully
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, heartbeat, .{});
    var sig: u8 = 0;
    var round: u32 = 0;
    while (sig != 1) {
        round += 1;
        if (round > 100) std.debug.panic("heartbeat: stuck", .{});
        sig = @resume(rt);
        if (round == 5) g_stop = true; // notify stop at round 5
    }
    // Timing: g_stop is set only after round 5's resume returns -> the loop condition inside that
    // resume is still false
    // (it skips another heartbeat, 6 in total); round 6's resume observes
    // g_stop and exits.
    if (g_beats != 6) std.debug.panic("beats want 6, got {d}", .{g_beats});
    if (round != 6) std.debug.panic("rounds want 6, got {d}", .{round});
}

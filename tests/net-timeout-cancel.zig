// Real scenario: a timeout cancel storm -- 4 "connections" have different io durations (different
// child yield counts);
// after round 2 the scheduler cancels all unfinished ones in bulk (timeout decision), and the next
// round finishes them all early.
// The done counter is incremented only by naturally completed connections -- a canceled one returns
// early and does not increment.
const std = @import("std");

var g_done: u32 = 0;

z_fn io(len: u32) u32 {
    var i: u32 = 0;
    while (i < len) : (i += 1) {
        @yield();
    }
    return len;
}

z_fn conn(id: u32) u32 {
    // the larger the id the longer the io (0/2/6/10 rounds)
    const len: u32 = if (id == 0) 0 else id * 2; // a z_call argument must be a simple expression
    const r = z_call io(len);
    if (id == 0) g_done += 1; // only the shortest one can finish naturally
    return r;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const F = @TypeOf(try @spawn(alloc, conn, .{0}));
    var tasks: [4]F = undefined;
    var sig: [4]u8 = .{ 0, 0, 0, 0 };
    tasks[0] = try @spawn(alloc, conn, .{0});
    tasks[1] = try @spawn(alloc, conn, .{1});
    tasks[2] = try @spawn(alloc, conn, .{2});
    tasks[3] = try @spawn(alloc, conn, .{3});
    var round: u32 = 0;
    while (true) {
        round += 1;
        if (round > 10) std.debug.panic("timeout-cancel: too many rounds", .{});
        var all_done = true;
        for (&sig, 0..) |*s, i| {
            if (s.* != 1) s.* = @resume(tasks[i]);
            if (s.* != 1) all_done = false;
        }
        if (all_done) break;
        if (round == 2) { // timeout decision: cancel everything still suspended
            for (sig, 0..) |s, i| {
                if (s != 1) @cancel(tasks[i]);
            }
        }
    }
    // Cancel semantics: @yield observes cancellation -- t2 (io4) and t3 (io6) are canceled at round 2 and
    // each returns early at its yield in round 5/6 (sig=1); t3 determines the total round count of 6.
    if (round != 6) std.debug.panic("rounds want 6, got {d}", .{round});
    if (g_done != 1) std.debug.panic("done want 1, got {d}", .{g_done});
}
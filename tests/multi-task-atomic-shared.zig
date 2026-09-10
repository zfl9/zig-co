// [R3 graduated] Multiple tasks sharing a global plus @atomicRmw atomic counting (a real
// concurrency scenario) --
// 3 workers each doing 3 atomic adds, driven interleaved; expect 9.

const std = @import("std");

var g_counter: u32 = 0;

z_fn worker(id: u32) u32 {
    var i: u32 = 0;
    while (i < 3) : (i += 1) {
        @yield();
        _ = @atomicRmw(u32, &g_counter, .Add, 1, .monotonic);
    }
    return id * 100 + i;
}

pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa = gpa_state.allocator();
    const F = @TypeOf(try @spawn(gpa, worker, .{0}));
    var tasks: [3]F = undefined;
    var sig: [3]u8 = .{ 0, 0, 0 };
    tasks[0] = try @spawn(gpa, worker, .{1});
    tasks[1] = try @spawn(gpa, worker, .{2});
    tasks[2] = try @spawn(gpa, worker, .{3});
    var round: u32 = 0;
    while (true) {
        round += 1;
        if (round > 30) @panic("too many rounds");
        var all_done = true;
        for (&sig, 0..) |*s, i| {
            if (s.* != 1) {
                s.* = @resume(tasks[i]);
                if (s.* != 1) all_done = false;
            }
        }
        if (all_done) break;
    }
    // 3 workers x 3 atomic adds = 9
    if (g_counter != 9) std.debug.panic("counter want 9, got {d}", .{g_counter});
    if (tasks[0].result != 103 or tasks[1].result != 203 or tasks[2].result != 303) {
        std.debug.panic("results wrong: {d} {d} {d}", .{ tasks[0].result, tasks[1].result, tasks[2].result });
    }
    std.debug.print("ok: shared atomic counter\n", .{});
}

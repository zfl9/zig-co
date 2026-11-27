// Multiple tasks sharing a global plus @atomicRmw atomic counting (a real
// concurrency scenario) --
// 3 workers each doing 3 atomic adds, driven interleaved; expect 9.

const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

var g_counter: u32 = 0;

zfn worker(id: u32) u32 {
    var i: u32 = 0;
    while (i < 3) : (i += 1) {
        _ = @yield();
        _ = @atomicRmw(u32, &g_counter, .Add, 1, .monotonic);
    }
    return id * 100 + i;
}

pub fn main() !void {
    var gpa_state: Heap = .{};
    defer gpa_state.deinit();
    const gpa = gpa_state.allocator();
    // NOTE: tasks driven round-robin via plain locals (no @TypeOf(spawn) array).
    const t0 = try @spawn(gpa, worker, .{1});
    defer t0.free(gpa);
    const t1 = try @spawn(gpa, worker, .{2});
    defer t1.free(gpa);
    const t2 = try @spawn(gpa, worker, .{3});
    defer t2.free(gpa);
    var round: u32 = 0;
    while (t0.state == .yielded or t1.state == .yielded or t2.state == .yielded) {
        round += 1;
        if (round > 30) return error.TooManyRounds;
        if (t0.state == .yielded) @resume(t0, .{});
        if (t1.state == .yielded) @resume(t1, .{});
        if (t2.state == .yielded) @resume(t2, .{});
    }
    // 3 workers x 3 atomic adds = 9
    if (g_counter != 9) return error.CounterWant9;
    if (t0.state.done != 103 or t1.state.done != 203 or t2.state.done != 303) {
        return error.ResultsWrong;
    }
    std.debug.print("ok: shared atomic counter\n", .{});
}

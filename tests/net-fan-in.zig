// Real scenario: fan-in aggregation -- 3 parallel workers (each with a z_call subtask) driven interleaved;
// after all finish, main aggregates the sum (simulating aggregating parallel request results).
const std = @import("std");

z_fn fetch(id: u32) u32 {
    @yield();
    return (id + 1) * 10;
}

z_fn worker(id: u32) u32 {
    const a = z_call fetch(id);
    @yield();
    const b = z_call fetch(id + 10);
    return a + b;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const F = @TypeOf(try @spawn(alloc, worker, .{0}));
    var tasks: [3]F = undefined;
    var sig: [3]u8 = .{ 0, 0, 0 };
    tasks[0] = try @spawn(alloc, worker, .{0});
    tasks[1] = try @spawn(alloc, worker, .{1});
    tasks[2] = try @spawn(alloc, worker, .{2});
    var round: u32 = 0;
    while (true) {
        round += 1;
        if (round > 20) std.debug.panic("fan-in: too many rounds", .{});
        var all_done = true;
        for (&sig, 0..) |*s, i| {
            if (s.* != 1) s.* = @resume(tasks[i]);
            if (s.* != 1) all_done = false;
        }
        if (all_done) break;
    }
    // worker0: (1+1)*10*2=40? a=10,b=110 -> 120; worker1: a=20,b=120 -> 140;
    // worker2: a=30,b=130 -> 160; sum=420
    const sum = tasks[0].result + tasks[1].result + tasks[2].result;
    if (sum != 420) std.debug.panic("fan-in sum want 420, got {d}", .{sum});
}
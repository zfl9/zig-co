// Real scenario: the accept loop (the core event-loop pattern) -- the scheduler loops resuming every
// unfinished connection handler each round; a handler simulates read request -> process (z_call
// subtask) -> write response,
// yielding between stages; a new "connection" is spawned dynamically inside the loop. Verifies
// interleaved completion and correct results.
const std = @import("std");

z_fn compute(n: u32) u32 {
    @yield();
    return n * 100;
}

z_fn conn(id: u32) u32 {
    @yield(); // read request (yields waiting for io)
    const r = z_call compute(id); // process
    @yield(); // write response (yields)
    return r + 1;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const c0 = try @spawn(alloc, conn, .{0});
    const c1 = try @spawn(alloc, conn, .{1});
    const c2 = try @spawn(alloc, conn, .{2});
    var sig: [3]u8 = .{ 0, 0, 0 };
    var rounds: u32 = 0;
    // accept loop: each round resumes every unfinished one (unfair round-robin)
    while (true) {
        rounds += 1;
        if (rounds > 20) std.debug.panic("accept-loop: too many rounds", .{});
        if (sig[0] != 1) sig[0] = @resume(c0);
        if (sig[1] != 1) sig[1] = @resume(c1);
        if (sig[2] != 1) sig[2] = @resume(c2);
        if (sig[0] == 1 and sig[1] == 1 and sig[2] == 1) break;
    }
    if (c0.result != 1) std.debug.panic("conn0: want 1, got {d}", .{c0.result});
    if (c1.result != 101) std.debug.panic("conn1: want 101, got {d}", .{c1.result});
    if (c2.result != 201) std.debug.panic("conn2: want 201, got {d}", .{c2.result});
    if (rounds < 3 or rounds > 6) std.debug.panic("rounds={d} out of range", .{rounds});
}
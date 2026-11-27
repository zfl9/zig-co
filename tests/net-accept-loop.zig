// Real scenario: the accept loop (the core event-loop pattern) -- the scheduler loops resuming every
// unfinished connection handler each round; a handler simulates read request -> process (zcall
// callee) -> write response, yielding between stages; a new "connection" is spawned dynamically
// inside the loop. Verifies interleaved completion and correct results.
const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

zfn compute(n: u32) u32 {
    _ = @yield();
    return n * 100;
}

// The spec's z-element classification forbids mixing zcall and @yield in one body: the bare
// suspension becomes a call into this leaf, which suspends the same number of times (zcall
// only connects; the leaf owns the parking).
zfn yield_leaf() void {
    _ = @yield();
}
zfn conn(id: u32) u32 {
    _ = zcall yield_leaf(); // read request (yields waiting for io)
    const r = zcall compute(id); // process
    _ = zcall yield_leaf(); // write response (yields)
    return r + 1;
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const c0 = try @spawn(alloc, conn, .{0});
    defer c0.free(alloc);
    const c1 = try @spawn(alloc, conn, .{1});
    defer c1.free(alloc);
    const c2 = try @spawn(alloc, conn, .{2});
    defer c2.free(alloc);
    var sig: [3]u8 = .{ 0, 0, 0 };
    var rounds: u32 = 0;
    // accept loop: each round resumes every unfinished one (unfair round-robin)
    while (true) {
        rounds += 1;
        if (rounds > 20) return error.TooManyRounds;
        if (sig[0] != 1) {
            if (c0.state == .yielded) @resume(c0, .{});
            if (c0.state == .done or c0.state == .canceled) sig[0] = 1;
        }
        if (sig[1] != 1) {
            if (c1.state == .yielded) @resume(c1, .{});
            if (c1.state == .done or c1.state == .canceled) sig[1] = 1;
        }
        if (sig[2] != 1) {
            if (c2.state == .yielded) @resume(c2, .{});
            if (c2.state == .done or c2.state == .canceled) sig[2] = 1;
        }
        if (sig[0] == 1 and sig[1] == 1 and sig[2] == 1) break;
    }
    if (c0.state.done != 1) return error.Conn0Want1;
    if (c1.state.done != 101) return error.Conn1Want101;
    if (c2.state.done != 201) return error.Conn2Want201;
    if (rounds < 3 or rounds > 6) return error.RoundsOutOfRange;
}

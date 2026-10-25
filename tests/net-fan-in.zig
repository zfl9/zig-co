// Real scenario: fan-in aggregation -- 3 parallel workers (each with a z_call subtask) driven interleaved;
// after all finish, main aggregates the sum (simulating aggregating parallel request results).
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

z_fn fetch(id: u32) u32 {
    _ = @yield();
    return (id + 1) * 10;
}

// The spec's z-element classification forbids mixing z_call and @yield in one body: the bare
// suspension becomes a call into this leaf, which suspends the same number of times (z_call
// only connects; the leaf owns the parking).
z_fn yield_leaf() void {
    _ = @yield();
}
z_fn worker(id: u32) u32 {
    const a = z_call fetch(id);
    _ = z_call yield_leaf();
    const b = z_call fetch(id + 10);
    return a + b;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    // NOTE: tasks stay individually named here for readability; an array of handles lowers too
    // (tests/task-array-dynamic-index.zig pins the dynamic-index case).
    const t0 = try @spawn(alloc, worker, .{0});
    const t1 = try @spawn(alloc, worker, .{1});
    const t2 = try @spawn(alloc, worker, .{2});
    var round: u32 = 0;
    while (t0.state == .yielded or t1.state == .yielded or t2.state == .yielded) {
        round += 1;
        if (round > 20) return error.TooManyRounds;
        if (t0.state == .yielded) @resume(t0, .{});
        if (t1.state == .yielded) @resume(t1, .{});
        if (t2.state == .yielded) @resume(t2, .{});
    }
    // worker0: (1+1)*10*2=40? a=10,b=110 -> 120; worker1: a=20,b=120 -> 140;
    // worker2: a=30,b=130 -> 160; sum=420
    const sum = t0.state.done + t1.state.done + t2.state.done;
    if (sum != 420) return error.SumWant420;
}

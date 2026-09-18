// Promoted from the G2 inbox: the producer publishes and then suspends (spec 1.1 wants a z
// element) and returns the unit's u32 shape, so the handshake keeps its subject.
const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// V72 graduated: spin-poll synchronization (a coroutine semaphore in embryo) -- the producer sets
// flag/data and the
// consumer polls the flag with yield until it holds, then reads data. A deterministic interleaving
// of the idiomatic async
// mutex/condition-wait pattern.
var flag: bool = false;
var data: u32 = 0;
z_fn producer() u32 {
    data = 100;
    flag = true;
    // Spec 1.1 wants a z element: the producer publishes, then suspends until the consumer is
    // done polling (the main loop drives this task to completion afterwards). The unit admits a
    // single root type, so the producer returns the same u32 shape as its sibling task.
    _ = @yield();
    return 0;
}
z_fn consumer() u32 {
    var spins: u32 = 0;
    while (!flag) {
        spins += 1;
        _ = @yield();
    }
    return data + spins;
}
pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa = gpa_state.allocator();
    const rp = try @spawn(gpa, producer, .{});
    const rc = try @spawn(gpa, consumer, .{});
    while (rp.state == .yielded) @resume(rp, .{});
    while (rc.state == .yielded) @resume(rc, .{});
    if (rc.state.done != 100) { std.debug.print("FAIL spin-handshake: {d}\n", .{rc.state.done}); return error.SnapshotViolation; }
    std.debug.print("ok spin-handshake: {d}\n", .{rc.state.done});
}

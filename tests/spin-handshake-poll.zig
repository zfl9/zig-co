// the producer publishes and then suspends (a zfn needs a
// element) and returns the unit's u32 shape, so the handshake keeps its subject.
const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// Spin-poll synchronization (a coroutine semaphore in embryo) -- the producer sets
// flag/data and the
// consumer polls the flag with yield until it holds, then reads data. A deterministic interleaving
// of the idiomatic async
// mutex/condition-wait pattern.
var flag: bool = false;
var data: u32 = 0;
zfn producer() u32 {
    data = 100;
    flag = true;
    // A zfn body needs a z element: the producer publishes, then suspends until the consumer is
    // done polling (the main loop drives this task to completion afterwards). The unit admits a
    // single root type, so the producer returns the same u32 shape as its sibling task.
    _ = @yield();
    return 0;
}
zfn consumer() u32 {
    var spins: u32 = 0;
    while (!flag) {
        spins += 1;
        _ = @yield();
    }
    return data + spins;
}
pub fn main() !void {
    var gpa_state: Heap = .{};
    defer gpa_state.deinit();
    const gpa = gpa_state.allocator();
    const rp = try @spawn(gpa, producer, .{});
    defer rp.free(gpa);
    const rc = try @spawn(gpa, consumer, .{});
    defer rc.free(gpa);
    while (rp.state == .yielded) @resume(rp, .{});
    while (rc.state == .yielded) @resume(rc, .{});
    if (rc.state.done != 100) {
        std.debug.print("FAIL spin-handshake: {d}\n", .{rc.state.done});
        return error.SnapshotViolation;
    }
    std.debug.print("ok spin-handshake: {d}\n", .{rc.state.done});
}

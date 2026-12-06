// the producer publishes and then suspends (a zfn needs a
// element) and returns the unit's u32 shape, so the handshake keeps its subject.
const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
// Spin-poll synchronization (a coroutine semaphore in embryo) -- the producer sets
// flag/data and the
// consumer polls the flag with yield until it holds, then reads data. A deterministic interleaving
// of the idiomatic coroutine
// mutex/condition-wait pattern.
var flag: bool = false;
var data: u32 = 0;
zfn producer() u32 {
    data = 100;
    flag = true;
    // A zfn body needs a z element: the producer publishes, then suspends until the consumer is
    // done polling (the main loop drives this task to completion afterwards). The unit admits a
    // single root type, so the producer returns the same u32 shape as its sibling task.
    @yield();
    return 0;
}
zfn consumer() u32 {
    var spins: u32 = 0;
    while (!flag) {
        spins += 1;
        @yield();
    }
    return data + spins;
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const rp = try @spawn(alloc, producer, .{});
    defer rp.free(alloc);
    const t_c = try @spawn(alloc, consumer, .{});
    defer t_c.free(alloc);
    while (rp.state == .yielded) @resume(rp, {});
    while (t_c.state == .yielded) @resume(t_c, {});
    if (t_c.state.done != 100) {
        std.debug.print("FAIL spin-handshake: {d}\n", .{t_c.state.done});
        return error.SnapshotViolation;
    }
    std.debug.print("ok spin-handshake: {d}\n", .{t_c.state.done});
}

const std = @import("std");
pub const ztask_meta = struct {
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
z_fn producer() void {
    data = 100;
    flag = true;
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

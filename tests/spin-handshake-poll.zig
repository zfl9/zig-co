const std = @import("std");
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
        @yield();
    }
    return data + spins;
}
pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa = gpa_state.allocator();
    const rp = try @spawn(gpa, producer, .{});
    const rc = try @spawn(gpa, consumer, .{});
    while (@resume(rp) != 1) {}
    while (@resume(rc) != 1) {}
    if (rc.result != 100) { std.debug.print("FAIL spin-handshake: {d}\n", .{rc.result}); return error.SnapshotViolation; }
    std.debug.print("ok spin-handshake: {d}\n", .{rc.result});
}

const std = @import("std");
// V72 转正：自旋轮询同步（协程信号量雏形）——producer 置 flag/data，
// consumer yield 轮询 flag 直到成立再读 data。真实 async 互斥/条件
// 等待惯用式的确定性交错版本。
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

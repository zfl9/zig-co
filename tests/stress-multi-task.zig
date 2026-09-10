const std = @import("std");
// Stress: 5 tasks driven interleaved with different suspend counts; the value assertions do not interfere.
// Expect: a=10 b=20 c=30 d=40 e=50, with interleaved signal sequences.
z_fn ta() u32 {
    @yield();
    @yield();
    return 10;
}
z_fn tb() u32 {
    @yield();
    @yield();
    @yield();
    return 20;
}
z_fn tc() u32 {
    @yield();
    return 30;
}
z_fn td() u32 {
    @yield();
    @yield();
    @yield();
    @yield();
    return 40;
}
z_fn te() u32 {
    @yield();
    @yield();
    return 50;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const ra = try @spawn(alloc, ta, .{});
    const rb = try @spawn(alloc, tb, .{});
    const rc = try @spawn(alloc, tc, .{});
    const rd = try @spawn(alloc, td, .{});
    const re = try @spawn(alloc, te, .{});
    var done: [5]u8 = .{ 0, 0, 0, 0, 0 };
    var out: [64]u8 = undefined;
    var n: usize = 0;
    while (done[0] != 1 or done[1] != 1 or done[2] != 1 or done[3] != 1 or done[4] != 1) {
        if (done[0] != 1) {
            done[0] = @resume(ra);
            out[n] = 'a' + done[0];
            n += 1;
        }
        if (done[1] != 1) {
            done[1] = @resume(rb);
            out[n] = 'b' + done[1];
            n += 1;
        }
        if (done[2] != 1) {
            done[2] = @resume(rc);
            out[n] = 'c' + done[2];
            n += 1;
        }
        if (done[3] != 1) {
            done[3] = @resume(rd);
            out[n] = 'd' + done[3];
            n += 1;
        }
        if (done[4] != 1) {
            done[4] = @resume(re);
            out[n] = 'e' + done[4];
            n += 1;
        }
    }
    if (ra.result != 10) @panic("ra mismatch");
    if (rb.result != 20) @panic("rb mismatch");
    if (rc.result != 30) @panic("rc mismatch");
    if (rd.result != 40) @panic("rd mismatch");
    if (re.result != 50) @panic("re mismatch");
    std.debug.print("t:{s}\n", .{out[0..n]});
}

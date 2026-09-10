const std = @import("std");
// Multiple tasks driven interleaved (the core event-loop scenario): two independent root frames
// resume alternately,
// each suspending and completing without interfering with the other (children slots and frame state
// are isolated).
// @spawn consumes each task's first suspend; the signal sequence:
//   resume ra: a's second suspend (0) -> 'a'; resume rb: b resumes -> done (1) -> 'c';
//   resume ra: a resumes -> done (1) -> 'b'.
// out = 'a'+0 'b'+1 'a'+1 = "acb"
z_fn task_a() u32 {
    @yield();
    @yield();
    return 10;
}
z_fn task_b() u32 {
    @yield();
    return 20;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const ra = try @spawn(alloc, task_a, .{});
    const rb = try @spawn(alloc, task_b, .{});
    var out: [8]u8 = undefined;
    var n: usize = 0;
    var sa: u8 = 0;
    var sb: u8 = 0;
    while (true) {
        if (sa != 1) {
            sa = @resume(ra);
            out[n] = 'a' + sa;
            n += 1;
        }
        if (sb != 1) {
            sb = @resume(rb);
            out[n] = 'b' + sb;
            n += 1;
        }
        if (sa == 1 and sb == 1) break;
    }
    std.debug.print("t:{s}\n", .{out[0..n]});
    if (ra.result != 10) @panic("value mismatch");
    if (rb.result != 20) @panic("value mismatch");
}

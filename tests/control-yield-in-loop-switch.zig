const std = @import("std");
// New scenario (v48 pre-scan recurses into condbr branches, v46 branch snapshots): a switch
// branch inside a loop with @yield. Each round takes a different branch by the parity of i, with
// 2/1 suspends each.
// Expect result = sum(1..8) = 36.
z_fn worker() u32 {
    var i: u32 = 1;
    var acc: u32 = 0;
    while (i <= 8) : (i += 1) {
        switch (i % 2) {
            0 => {
                @yield();
                acc += i;
            },
            else => {
                @yield();
                @yield();
                acc += i;
            },
        }
    }
    return acc;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    var sig: u8 = 0;
    var round: usize = 0;
    while (sig != 1) {
        sig = @resume(rt);
        round += 1;
        if (round > 500) @panic("too many rounds");
    }
    if (rt.result != 36) @panic("value mismatch");
    std.debug.print("r:{d}\n", .{rt.result});
}
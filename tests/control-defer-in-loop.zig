const std = @import("std");
// @yield in a loop interleaved with defer: the suspend (jumping to lyield) bypasses the defer; each
// iteration runs its
// defer normally on completion (after resume), and the loop exits when done
z_fn worker() u32 {
    var i: u32 = 0;
    while (i < 3) : (i += 1) {
        defer std.debug.print("d{d} ", .{i});
        @yield();
    }
    return i;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    var n: u32 = 0;
    var sig: u8 = undefined;
    while (true) {
        sig = @resume(rt);
        n += 1;
        if (sig == 1) break;
    }
    std.debug.print("n={d}\n", .{n});
    if (rt.result != 3) @panic("value mismatch");
}

const std = @import("std");
// comptime constant local across a suspend: a comptime value occupies no frame slot and has no
// snapshot problem; expect 5.
z_fn job() u32 {
    const val: u32 = comptime 5;
    @yield();
    const result = val;
    if (result != 5) @panic("comptime local cross-suspend violated");
    return result;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (@resume(rt) != 1) {}
    if (rt.result != 5) @panic("wrong result");
}

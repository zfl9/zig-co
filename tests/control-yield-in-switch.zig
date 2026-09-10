const std = @import("std");
// G6: @yield inside a switch branch
z_fn worker(tag: u8) u32 {
    switch (tag) {
        0 => {
            @yield();
            return 100;
        },
        1 => {
            @yield();
            @yield();
            return 200;
        },
        else => return 300,
    }
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{1});
    const s1 = @resume(rt);
    const s2 = @resume(rt);
    const s3 = @resume(rt);
    std.debug.print("t:{d}{d}{d}\n", .{ s1, s2, s3 });
    if (rt.result != 200) @panic("value mismatch");
}

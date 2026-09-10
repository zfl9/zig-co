// Expect: link succeeds + RUN=0 (user arguments enter frame slots; the first L2a run with arguments).
const std = @import("std");

z_fn leaf(out: *u32) void {
    out.* = 7;
    @yield();
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    var out: u32 = 0;
    const t = try @spawn(gpa.allocator(), leaf, .{&out});
    _ = t;
    if (out != 7) return error.BadResult;
}

// Expect: link succeeds + RUN=0 (user arguments enter frame slots).
const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");

zfn leaf(out: *u32) void {
    out.* = 7;
    @yield();
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    var out: u32 = 0;
    const t = try @spawn(gpa.allocator(), leaf, .{&out});
    defer settle_and_free(t, gpa.allocator());
    if (out != 7) return error.BadResult;
}

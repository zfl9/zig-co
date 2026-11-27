// Expect: link succeeds + RUN=0 (user arguments enter frame slots).
const std = @import("std");
const settleAndFree = @import("lib/task.zig").settleAndFree;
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
    defer settleAndFree(t, gpa.allocator());
    if (out != 7) return error.BadResult;
}

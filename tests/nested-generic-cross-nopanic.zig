// [graduated V85] Nested generic container isolation variant: keep the defer, drop the panic check block
// (return a fixed value 7) -- verifies that the defer path (deinit consuming the frame-slot
// pointer) is healthy.
const std = @import("std");

z_fn job(alloc2: std.mem.Allocator) !u32 {
    var outer: std.ArrayList(std.ArrayList(u8)) = .empty;
    defer outer.deinit(alloc2);
    var inner: std.ArrayList(u8) = .empty;
    defer inner.deinit(alloc2);
    try outer.append(alloc2, inner);
    return @as(u32, 7);
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{gpa.allocator()});
    while (@resume(rt) != 1) {}
    const got: u32 = try rt.result;
    if (got != 7) {
        std.debug.print("FAIL nested-generic-cross-nopanic: got {d} want 7\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok nested-generic-cross-nopanic: {d}\n", .{got});
}

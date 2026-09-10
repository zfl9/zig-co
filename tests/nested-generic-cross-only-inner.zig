// [graduated V85] Nested generic container isolation variant: append only inner, no yield -- verifies
// the inner append path is healthy. Expect 42 (6*7).
const std = @import("std");

z_fn job(alloc2: std.mem.Allocator) !u32 {
    var outer: std.ArrayList(std.ArrayList(u8)) = .empty;
    defer outer.deinit(alloc2);
    var inner: std.ArrayList(u8) = .empty;
    defer inner.deinit(alloc2);
    try inner.append(alloc2, 6);
    return @intCast(inner.items[0] * 7);
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{gpa.allocator()});
    while (@resume(rt) != 1) {}
    const got: u32 = try rt.result;
    if (got != 42) {
        std.debug.print("FAIL nested-generic-cross-only-inner: got {d} want 42\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok nested-generic-cross-only-inner: {d}\n", .{got});
}

// [graduated V85] The nested generic container ArrayList(ArrayList(u8)) across a suspend (formerly
// tests-bug).
// Main case: append before the yield is fine; the same op after the yield crashed (once SIGSEGV 0x30) --
// stable after the V84 root-cause fix. Expect 42 (6*7).
const std = @import("std");

z_fn job(alloc2: std.mem.Allocator) !u32 {
    var outer: std.ArrayList(std.ArrayList(u8)) = .empty;
    defer outer.deinit(alloc2);
    var inner: std.ArrayList(u8) = .empty;
    defer inner.deinit(alloc2);
    try inner.append(alloc2, 6);
    try outer.append(alloc2, inner);
    @yield();
    try outer.append(alloc2, inner);
    return outer.items[0].items[0] * 7;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{gpa.allocator()});
    while (@resume(rt) != 1) {}
    const got: u32 = try rt.result;
    if (got != 42) {
        std.debug.print("FAIL nested-generic-cross: got {d} want 42\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok nested-generic-cross: {d}\n", .{got});
}

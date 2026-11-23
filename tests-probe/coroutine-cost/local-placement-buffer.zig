// [coroutine cost: local placement] A 1 KB buffer used before the suspension vs across it. The
// 1853d5ab reading kept both in the frame under the old address_outlives_run rule; the current
// AllocStorage.Flow keeps a same-segment derived access on the stack, so this is a historical waterline.
// Run: ./work/suites/run-coroutine-cost.sh local-placement
// Reading: docs/discussions/2026-10-28-coroutine-memory-layout-and-runtime-cost.md §6.5.
const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
zfn transient(seed: u32) u32 {
    var buf: [1024]u8 = undefined;
    buf[0] = @intCast(seed);
    const v = buf[0];
    _ = @yield();
    return v;
}
zfn crossing(seed: u32) u32 {
    var buf: [1024]u8 = undefined;
    buf[0] = @intCast(seed);
    _ = @yield();
    return buf[0];
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    defer _ = gpa.deinit();
    const alloc = gpa.allocator();
    const a = try @spawn(alloc, transient, .{7});
    const b = try @spawn(alloc, crossing, .{7});
    std.debug.print("transient alloc_size={d} crossing alloc_size={d}\n", .{ a.alloc_size, b.alloc_size });
    while (a.state == .yielded) @resume(a, .{});
    while (b.state == .yielded) @resume(b, .{});
    a.free(alloc);
    b.free(alloc);
}

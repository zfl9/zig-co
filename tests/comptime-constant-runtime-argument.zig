const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
// A runtime parameter plus a call-site comptime constant for a generic-style zfn task: zfn
// parameters cannot be comptime at frame declaration time, so the constant travels as a runtime
// argument. Expect fill of 8 entries to return 8 with buf[7] == 14.
zfn fill(buf: []u32, size: usize) u32 {
    @yield();
    var i: usize = 0;
    while (i < size) : (i += 1) buf[i] = @intCast(i * 2);
    return @intCast(size);
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    var buf: [8]u32 = undefined;
    const task = try @spawn(alloc, fill, .{ &buf, @as(usize, 8) });
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, {});
    if (task.state.done != 8 or buf[7] != 14) {
        std.debug.print("FAIL comptime-constant-runtime-argument: {d} {d}\n", .{ task.state.done, buf[7] });
        return error.SnapshotViolation;
    }
    std.debug.print("ok comptime-constant-runtime-argument: {d} {d}\n", .{ task.state.done, buf[7] });
}

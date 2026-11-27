const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
// @alignCast raises the alignment and then derefs across a suspend (a high-risk value-transform guard shape).
// Expect: 10 (p.* reads 5+5; p points at arr inside the frame -- a stable self-referential pointer).

zfn job() u32 {
    var arr: [8]u8 align(4) = [_]u8{0} ** 8;
    const pa: *align(4) u8 = @alignCast(&arr[0]);
    const p: *u32 = @ptrCast(pa);
    p.* = 5;
    @yield();
    return p.* + p.*;
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const task = try @spawn(heap.allocator(), job, .{});
    defer task.free(heap.allocator());
    while (task.state == .yielded) @resume(task, {});
    const got: u32 = task.state.done;
    if (got != 10) {
        std.debug.print("FAIL aligncast-cross: got {d} want 10\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok aligncast-cross: {d}\n", .{got});
}

// A packed struct bitfield snapshot across a suspend plus a user write before it: `v = p.b` keeps
// 7 while `p.b` is rewritten to 4; result is 7 * 100 + 9 = 709.
const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
const P = packed struct { a: u3, b: u5, c: u8 };
zfn job() u32 {
    var p: P = .{ .a = 3, .b = 7, .c = 9 };
    const v = p.b;
    p.b = 4;
    @yield();
    return @as(u32, v) * 100 + p.c;
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const task = try @spawn(heap.allocator(), job, .{});
    defer task.free(heap.allocator());
    while (task.state == .yielded) @resume(task, {});
    const got: u32 = task.state.done;
    if (got != 709) {
        std.debug.print("FAIL packed-field-snapshot-cross: got {d} want 709\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok packed-field-snapshot-cross: {d}\n", .{got});
}

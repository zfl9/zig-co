const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
// An enum value copy snapshot across a suspend: `const v: Color = c` keeps green(1) while `c` is
// rewritten to .blue before the yield. Result: 1 * 1000 + 2 = 1002.
const Color = enum { red, green, blue };

zfn job() u32 {
    var c = Color.green;
    const v: Color = c;
    c = .blue;
    @yield();
    return @as(u32, @intFromEnum(v)) * 1000 + @as(u32, @intFromEnum(c));
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const task = try @spawn(heap.allocator(), job, .{});
    defer task.free(heap.allocator());
    while (task.state == .yielded) @resume(task, {});
    const expected: u32 = 1002;
    if (task.state.done != expected) {
        std.debug.print("FAIL enum-var-copy-snapshot: got {d} want 1002\n", .{task.state.done});
        return error.SnapshotViolation;
    }
    std.debug.print("ok enum-var-copy-snapshot: {d}\n", .{task.state.done});
}

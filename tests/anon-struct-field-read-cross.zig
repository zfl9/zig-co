const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
// An anonymous struct across a suspend: `s.x` copied to `v` before `s.x` is rewritten to 9;
// snapshot result 5 * 1000 + 9 = 5009.
zfn job() u32 {
    var s = struct { x: u32, y: u32 }{ .x = 5, .y = 3 };
    const v = s.x;
    s.x = 9;
    @yield();
    return v * 1000 + s.x;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const task = try @spawn(heap.allocator(), job, .{});
    defer task.free(heap.allocator());
    while (task.state == .yielded) @resume(task, {});
    std.debug.print("ok: {d}\n", .{task.state.done});
    if (task.state.done != 5009) {
        std.debug.print("FAIL anon-struct-field-read-cross: got {d} want 5009\n", .{task.state.done});
        return error.SnapshotViolation;
    }
}

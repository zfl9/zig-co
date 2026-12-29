const std = @import("std");
const Heap = @import("lib/Heap.zig");
// A named struct field snapshot across a suspend: `const v = s.x` keeps 5 while `s.x` is written
// to 9 before the yield; result is 5 * 1000 + 9 = 5009.
zfn job() u32 {
    var s = Pair{ .x = 5, .y = 3 };
    const v = s.x;
    s.x = 9;
    @yield();
    const result = v * 1000 + s.x;
    if (result != 5009) @panic("snapshot violation");
    return result;
}

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
const Pair = struct { x: u32, y: u32 };

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const task = try @spawn(heap.allocator(), job, .{});
    defer task.free(heap.allocator());
    while (task.state == .yielded) @resume(task, {});
    std.debug.print("ok: {d}\n", .{task.state.done});
}

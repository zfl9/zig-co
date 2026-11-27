const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// A call result of vector type: the callee writes it through the result pointer the caller
// handed over, which points into the caller's frame. The frame reaches a body as the byte slice
// spawn_alloc returned, so the callee may not claim more alignment for that destination than a
// byte, or the store becomes an aligned move that faults on a frame that landed low.
zfn make(seed: u32) @Vector(4, u32) {
    _ = @yield();
    return .{ seed, seed + 1, seed + 2, seed + 3 };
}
zfn job() u32 {
    // Forces a second frame slot so the vector result slot is not the first thing laid down.
    const pad: u8 = 7;
    const v = zcall make(pad + 4);
    return v[0] * 1000 + v[3];
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const task = try @spawn(alloc, job, .{});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, .{});
    // seed = 11 -> {11, 12, 13, 14} -> 11_000 + 14
    if (task.state.done != 11014) return error.Want11014;
    std.debug.print("ok {d}\n", .{task.state.done});
}

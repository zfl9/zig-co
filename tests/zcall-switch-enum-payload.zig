const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// Switch over a tagged union with payload capture, zcall inside the prong and a value read
// across the suspend. The prong that returns an error takes a different path out of the
// dispatch, so the arm's tail is that prong's own terminal. Expect 3*(4+8) = 36.
const Ev = union(enum) { inc: u32, nop };
zfn leaf(v: u32) u32 {
    _ = @yield();
    return v * 3;
}
zfn worker(e: Ev) u32 {
    var r: u32 = 0;
    switch (e) {
        .inc => |x| {
            r = zcall leaf(x);
        },
        .nop => {
            r = 7;
        },
    }
    const out = zcall leaf(r);
    return out;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const task = try @spawn(alloc, worker, .{Ev{ .inc = 4 }});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, .{});
    if (task.state.done != 36) return error.Want36;
}

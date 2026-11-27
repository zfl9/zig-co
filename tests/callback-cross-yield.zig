const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// ordinary callback across a suspend
// Inside a zfn, const cb = S.f is bound, then @yield, then a call; verifies function pointers and
// container methods across segments through a frame slot.
const S = struct {
    fn add(a: u32, b: u32) u32 {
        return a + b;
    }
};
zfn worker() u32 {
    const cb = S.add;
    const x: u32 = 3;
    _ = @yield();
    return cb(x, 4);
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const rt = try @spawn(gpa.allocator(), worker, .{});
    defer rt.free(gpa.allocator());
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state.done != 7) return error.CallbackCrossFail;
}

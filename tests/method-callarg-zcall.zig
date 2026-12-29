// A method-call receiver refreshed across segments: `c.bump(zcall leaf(5))` resolves the receiver
// before the suspension and replays the field call with a refreshed instance map. Also covers
// `var c = C{}` promoting into the frame. Expect 5.
const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
zfn leaf(v: u32) u32 {
    @yield();
    return v;
}
const C = struct {
    n: u32 = 0,
    fn bump(self: *C, x: u32) u32 {
        self.n += x;
        return self.n;
    }
};
zfn worker() u32 {
    var c = C{};
    const r1 = c.bump(zcall leaf(5));
    return r1;
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const task = try @spawn(alloc, worker, .{});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, {});
    if (task.state.done != 5) return error.Want5;
}

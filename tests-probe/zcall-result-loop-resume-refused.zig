// A loop whose body holds a zcall of its own: that call's continuation is a drive root inside the
// loop, so a preheader load would not have run on a drive that resumes there. The preheader guard
// refuses the container for exactly that reason, a loop-carried path between the two reads crosses
// the body's suspend (so each read keeps its own load), and both loads stay inside the loop.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn child() u32 {
    _ = @yield();
    return 7;
}

zfn child2() void {
    _ = @yield();
}

zfn worker() u32 {
    const r = zcall child();
    var total: u32 = 0;
    var i: u32 = 0;
    while (i < 3) : (i += 1) {
        if (i == 1) {
            zcall child2();
        }
        total +%= r;
        total ^= r << 1;
    }
    return total;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const t = try @spawn(alloc, worker, .{});
    defer t.free(alloc);
    if (t.state != .yielded) return error.NotYielded;
    @resume(t, {});
    if (t.state != .yielded) return error.NotYielded;
    @resume(t, {});
    // r = 7, r << 1 = 14: ((0 + 7) ^ 14) = 9, ((9 + 7) ^ 14) = 30, ((30 + 7) ^ 14) = 43.
    if (t.state.done != 43) return error.ValueMismatch;
}

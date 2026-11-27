// A parameter read only after the loop has finished: the prologue must not reload it on every drive.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn worker(k: u32) u32 {
    var a: u32 = 0;
    var i: u32 = 0;
    while (i < 3) : (i += 1) {
        @yield();
        a +%= i;
    }
    return a +% k;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const t = try @spawn(alloc, worker, .{5});
    defer t.free(alloc);
    while (t.state == .yielded) @resume(t, {});
    if (t.state.done != 8) return error.ValueMismatch;
}

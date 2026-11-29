// A parameter read after a zcall inside a loop: the zcall continuation can reach the reader in the
// same drive, so the reader repeats within a drive. The load still stays in the prologue, and the
// reason is the suspension between the container and the reader rather than the number of roots: a
// drive that resumes at the continuation enters inside the loop, so the preheader's load has not run
// on the path that reaches this reader (`param-load-placement ... reason=anchor-crosses-suspend`).
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn leaf(v: u32) u32 {
    if (v > 1000) @yield();
    return v + 1;
}

zfn worker(k: u32) u32 {
    var acc: u32 = 0;
    var i: u32 = 0;
    while (i < 3) : (i += 1) {
        const v = zcall leaf(i);
        acc +%= v + k;
    }
    return acc;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const t = try @spawn(alloc, worker, .{4});
    defer t.free(alloc);
    while (t.state == .yielded) @resume(t, {});
    if (t.state.done != 18) return error.ValueMismatch;
}

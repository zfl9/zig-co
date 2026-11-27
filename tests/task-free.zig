// `Task.free` hands the one allocation back from the head alone: the freeing side learns
// the length and the alignment from the stored fields, bit for bit, so the allocator's slot
// math agrees. Both terminal states free; the leak-checked heap finding no leak is the evidence
// that the recorded pair was exact.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn worker() u32 {
    @yield();
    return 7;
}

zfn cancellee() u32 {
    @yield();
    return 0;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();

    const t = try @spawn(alloc, worker, .{});
    while (t.state == .yielded) @resume(t, {});
    if (t.state != .done) return error.NotDone;
    t.free(alloc);

    const c = try @spawn(alloc, cancellee, .{});
    @cancel(c, {});
    while (c.state == .yielded) @resume(c, {});
    if (c.state != .canceled) return error.NotCanceled;
    c.free(alloc);
}

// No reader at all: a yield with runtime bits still parks and still enters `yield_frame_requests`,
// but nothing names its result, so `SlotLayout.zInstResultStaysInSegment` walks an empty user list,
// answers direct, and the body holds no save, no slot and no load. The gear vocabulary is per value,
// not per value-that-is-used.
const std = @import("std");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = u32;
};

zfn worker() u32 {
    _ = @yield();
    return 5;
}

pub fn main() !void {
    const t = try @spawn(std.heap.page_allocator, worker, .{});
    defer t.free(std.heap.page_allocator);
    if (t.state != .yielded) return error.NotYielded;
    @resume(t, 9);
    if (t.state.done != 5) return error.ValueMismatch;
}

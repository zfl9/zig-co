// `Task.free` hands the one allocation back from the head alone: the freeing side learns
// the length and the alignment from the stored fields, bit for bit, so the allocator's slot
// math agrees. Both terminal states free; a general-purpose allocator that finds no leak is
// the evidence that the recorded pair was exact.
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

z_fn worker() u32 {
    _ = @yield();
    return 7;
}

z_fn cancellee() u32 {
    _ = @yield();
    return 0;
}

pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa = gpa_state.allocator();

    const t = try @spawn(gpa, worker, .{});
    while (t.state == .yielded) @resume(t, .{});
    if (t.state != .done) return error.NotDone;
    t.free(gpa);

    const c = try @spawn(gpa, cancellee, .{});
    @cancel(c, .{});
    while (c.state == .yielded) @resume(c, .{});
    if (c.state != .canceled) return error.NotCanceled;
    c.free(gpa);

    if (gpa_state.deinit() == .leak) return error.Leaked;
}

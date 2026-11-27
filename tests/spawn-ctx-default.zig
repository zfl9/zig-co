// The task head's ctx field holds a value of the module's `ZTaskContext` type, so the spawn
// site initializes it with that type's own default field values -- the value a literal of that type
// with no field named would hold. The marker is deliberately neither zero nor 0xaa (the byte Debug
// and ReleaseSafe fill undefined memory with), so a zeroed or poison-filled head cannot pass this
// test by accident.

const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    marker: u32 = 0x5A5A5A5A,
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

zfn read_marker() u32 {
    // Suspend first: the value must survive the frame round trip, not only the head init.
    _ = @yield();
    return @task().ctx.marker;
}

pub fn main() !void {
    var gpa_state: Heap = .{};
    defer gpa_state.deinit();
    const gpa = gpa_state.allocator();
    const task = try @spawn(gpa, read_marker, .{});
    defer task.free(gpa);
    // Written before the first lowered zfn call, so it is observable without any resume.
    if (task.ctx.marker != 0x5A5A5A5A) return error.CtxNotDefault;
    while (task.state == .yielded) @resume(task, .{});
    if (task.state.done != 0x5A5A5A5A) return error.CtxLostAcrossResume;
}

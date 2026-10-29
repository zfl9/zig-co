// error: cannot assign to @Task().state: the head field is reserved (only ctx is user writable)
// The state union carries two payload variants. `state.done` is pinned by
// rej-task-state-payload-store.zig; this pins the other one, `state.resuming`, so the guard is
// proven to walk past any union payload rather than special-casing `done`. A user write here would
// forge the resume context the driver stores on the next drive.
const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = u32;
};

zfn worker() u32 {
    _ = @yield();
    @task().state.resuming = 5;
    return 0;
}

pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    _ = try @spawn(gpa_state.allocator(), worker, .{});
}

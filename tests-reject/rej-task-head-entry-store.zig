// error: cannot assign to @Task().entry: the head field is reserved (only ctx is user writable)
// The entry pointer is the synthesized drive target. A user store would redirect later
// @resume/@cancel calls away from the frame and state machine this task was created with.
// Reads stay legal for observation only; driving a task must go through the primitives.
const std = @import("std");
pub const ZContext = struct {
    pub const Result = u32;
};

zfn worker() u32 {
    _ = @yield();
    @task().entry = undefined;
    return 0;
}

pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    _ = try @spawn(gpa_state.allocator(), worker, .{});
}

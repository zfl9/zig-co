// error: cannot assign to @Task().state: the head field is reserved (only userdata is user writable)
// The state carries the drive protocol, payload included: a user write to `state.done` would let a
// reader observe a result that no actor ever produced, so the guard follows the pointer chain past the
// union payload back to the head field that owns it.
const std = @import("std");
pub const ztask_traits = struct { pub const Result = u32; };

z_fn actor() u32 {
    _ = @yield();
    @task().state.done = 7;
    return 0;
}

pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    _ = try @spawn(gpa_state.allocator(), actor, .{});
}

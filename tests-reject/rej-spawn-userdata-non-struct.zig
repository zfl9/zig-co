// error: ztask_traits must be a struct, so that its default value can initialize @task().userdata
// The task head stores a value of the traits type, so that type must be able to produce a default
// one; a non-struct has no such value form. The error comes from the traits lookup itself, the same
// one every z primitive performs, so it is reported before any spawn-specific check.
const std = @import("std");
pub const ztask_traits = u32;

z_fn idle() u32 {
    _ = @yield();
    return 0;
}

pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa = gpa_state.allocator();
    _ = try @spawn(gpa, idle, .{});
}

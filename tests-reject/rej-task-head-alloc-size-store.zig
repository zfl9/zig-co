// error: cannot assign to @Task().alloc_size: the head field is reserved (only ctx is user writable)
// Task.free passes this length to rawFree. A user store would release a slice whose size no longer
// describes the head-plus-frame allocation that @spawn made.
const std = @import("std");
pub const ZContext = struct {
    pub const Result = u32;
};

zfn worker() u32 {
    _ = @yield();
    @task().alloc_size = 1;
    return 0;
}

pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    _ = try @spawn(gpa_state.allocator(), worker, .{});
}

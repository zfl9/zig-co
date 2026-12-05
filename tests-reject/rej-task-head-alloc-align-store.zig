// error: cannot assign to @Task().alloc_align: the head field is reserved (only ctx is user writable)
// The drive derives the root frame offset from this value, and free passes it back bit-for-bit
// to the allocator. A user store could move the frame or break the allocation's alignment pair.
const std = @import("std");
pub const ZContext = struct {
    pub const Result = u32;
};

zfn worker() u32 {
    _ = @yield();
    @task().alloc_align = 1;
    return 0;
}

pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    _ = try @spawn(gpa_state.allocator(), worker, .{});
}

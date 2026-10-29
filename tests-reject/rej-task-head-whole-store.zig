// error: cannot assign to the whole @Task(): only its ctx field is user writable
// A whole-head assignment rewrites every reserved field at once -- the drive entry, the frame offset,
// the allocation size and the protocol state -- so it is refused outright instead of field by field.
const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = u32;
};

zfn worker() u32 {
    _ = @yield();
    @task().* = undefined;
    return 0;
}

pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    _ = try @spawn(gpa_state.allocator(), worker, .{});
}

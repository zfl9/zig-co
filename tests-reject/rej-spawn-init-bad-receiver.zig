// error: ztask_traits.init must take *@This() as its first parameter
// The receiver is the head field's own address, supplied by the spawn prologue; a hook that
// takes anything else would be called with a pointer it cannot use. Checked up front because the
// pass assembles the call without re-reading this signature.
const std = @import("std");
pub const ztask_traits = struct {
    value: u32,
    pub const Result = u32;
    pub const ResumeArg = struct {};

    pub fn init(self: *u32) void {
        self.* = 1;
    }
};

z_fn leaf() u32 {
    _ = @yield();
    return @task().userdata.value;
}
pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa = gpa_state.allocator();
    _ = try @spawn(gpa, leaf, .{}, .{});
}

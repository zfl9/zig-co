// error: ztask_traits.init needs a non-zero-sized userdata
// The hook's receiver is the address of the head field, and a zero-sized field has no address to
// point at, so there is nothing for it to construct. Refused here rather than silently skipped
// at the store the pass would otherwise emit.
const std = @import("std");
pub const ztask_traits = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};

    pub fn init(self: *@This()) void {
        _ = self;
    }
};

z_fn leaf() u32 {
    _ = @yield();
    return 0;
}
pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa = gpa_state.allocator();
    _ = try @spawn(gpa, leaf, .{}, .{});
}

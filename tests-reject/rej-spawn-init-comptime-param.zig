// error: ztask_traits.init must not take comptime parameters
// A comptime argument would have to arrive as an interned value, and a spawn site's argument
// tuple cannot carry one; refusing it here keeps the failure at the declaration instead of
// leaving the monomorphizer to misread the assembled call.
const std = @import("std");
pub const ztask_traits = struct {
    value: u32,
    pub const Result = u32;
    pub const ResumeArg = struct {};

    pub fn init(self: *@This(), comptime seed: u32) void {
        self.value = seed;
    }
};

z_fn leaf() u32 {
    _ = @yield();
    return @task().userdata.value;
}
pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa = gpa_state.allocator();
    _ = try @spawn(gpa, leaf, .{}, .{3});
}

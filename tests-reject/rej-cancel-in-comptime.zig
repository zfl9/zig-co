// error: @cancel cannot be used in comptime blocks
const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = void;
    pub const ResumeArg = struct {};
};
z_fn leaf() void {
    _ = @yield();
    comptime {
        @cancel(undefined, .{});
    }
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const t = try @spawn(gpa.allocator(), leaf, .{});
    _ = t;
}

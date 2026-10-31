// error: @resume is not allowed in a comptime block
const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = void;
    pub const ResumeArg = struct {};
};
zfn leaf() void {
    _ = @yield();
    comptime {
        @resume(undefined, .{});
    }
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const t = try @spawn(gpa.allocator(), leaf, .{});
    _ = t;
}

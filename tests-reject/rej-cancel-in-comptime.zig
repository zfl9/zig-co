// error: @cancel is not allowed in a comptime block
const std = @import("std");
pub const ZContext = struct {
    pub const Result = void;
    pub const ResumeArg = void;
};
zfn leaf() void {
    @yield();
    comptime {
        @cancel(undefined, {});
    }
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const t = try @spawn(gpa.allocator(), leaf, .{});
    _ = t;
}

// Control for `tests/resume-in-switch-arm.zig`: the same resume sites, one per cond arm of an `if`.
// The drive search reaches cond arms, so this lowers and runs -- which is what makes the switch-arm
// case a statement about switch arms rather than about arms in general.
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = void;
    pub const ResumeArg = struct {};
};

z_fn counter(limit: u32) void {
    var i: u32 = 0;
    while (i < limit) : (i += 1) {
        _ = @yield();
    }
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const root = try @spawn(alloc, counter, .{3});
    var i: u32 = 0;
    while (i < 3) : (i += 1) {
        if (i == 0) {
            @resume(root, .{});
        } else {
            @resume(root, .{});
        }
    }
    std.debug.assert(root.state == .done);
    std.debug.print("resume-in-if-arm ok\n", .{});
}

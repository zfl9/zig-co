// Probe: a `@resume` whose AIR instruction lands directly in a switch case body.
// The drive search is documented to skip switch arms ("for now"), so this pins what a
// legal driver shape does end to end. The twin `resume-in-if-arm.zig` puts the same
// resume in a cond arm, which the search does reach.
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
        switch (i) {
            0 => @resume(root, .{}),
            else => @resume(root, .{}),
        }
    }
    std.debug.assert(root.state == .done);
    std.debug.print("resume-in-switch-arm ok\n", .{});
}

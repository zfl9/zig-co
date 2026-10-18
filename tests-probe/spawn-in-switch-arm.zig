// Probe: a `@spawn` whose AIR instruction lands directly in a switch case body.
// `z_spawn` is found by the same pseudo search the drive layer uses, so the switch arm
// makes it invisible the same way. The branch is a runtime function parameter on purpose:
// a comptime constant would fold the switch away and never emit the case bodies.
// Twin of `resume-in-switch-arm.zig` for the spawn family; `z_call` in a switch arm is
// covered by the operand walk and compiles today.
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = void;
    pub const ResumeArg = struct {};
};

z_fn counter(limit: u32) void {
    _ = limit;
    _ = @yield();
}

fn drive(which: u32) !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const root = switch (which) {
        0 => try @spawn(alloc, counter, .{1}),
        else => try @spawn(alloc, counter, .{2}),
    };
    @resume(root, .{});
    std.debug.assert(root.state == .done);
}

pub fn main() !void {
    try drive(1);
    std.debug.print("spawn-in-switch-arm ok\n", .{});
}

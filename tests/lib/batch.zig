// Shared dispatcher for generated batch roots (`tests/.z-batch-*.zig`).
//
// A batch root is one compilation unit: it imports all cases that share a compatible
// `ZTaskContext` and calls this module with a table mapping each case name to its `main`. The matrix
// engine runs the binary once per case with the case name as argv[1], so a panic or a process-global
// value in one case cannot leak into another even though the code was compiled together.

const std = @import("std");

pub const Case = struct {
    name: []const u8,
    run: *const fn () anyerror!void,
};

pub fn dispatch(cases: []const Case) !void {
    const allocator = std.heap.page_allocator;
    const args = try std.process.argsAlloc(allocator);
    defer std.process.argsFree(allocator, args);

    if (args.len == 2 and std.mem.eql(u8, args[1], "--list")) {
        for (cases) |case| std.debug.print("{s}\n", .{case.name});
        return;
    }
    if (args.len != 2) {
        std.debug.print("usage: {s} <case> | --list\n", .{args[0]});
        std.process.exit(2);
    }
    for (cases) |case| {
        if (std.mem.eql(u8, case.name, args[1])) return case.run();
    }
    std.debug.print("unknown case: {s}\n", .{args[1]});
    std.process.exit(2);
}

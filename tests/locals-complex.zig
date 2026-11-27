const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// Composite locals combinations across a suspend (second-stage full coverage: nested arrays,
// optionals, pointers, error unions)
// Nested array [2][3]u32: array_type(2, array_type(3, u32)) -- the elem instruction resolves
// recursively and lazily
// ?u32: optional_type--*const u32: ptr_type--E!u32: error_union_type
const Err = error{Bad};
zfn worker() u32 {
    var grid: [2][3]u32 = .{ .{ 1, 2, 3 }, .{ 4, 5, 6 } };
    const opt: ?u32 = 7;
    const p: *const u32 = &grid[0][2];
    const eu: Err!u32 = 9;
    _ = @yield();
    grid[1][1] += opt.? + p.*;
    return grid[1][1] + (eu catch 0);
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const task = try @spawn(alloc, worker, .{});
    defer task.free(alloc);
    // Re-driving a done task is UB, so drive exactly to completion.
    while (task.state == .yielded) @resume(task, .{});
    // grid[1][1]=5, opt.?=7, p.*=grid[0][2]=3 -> 5+10+9(eu catch)=24
    if (task.state.done != 24) return error.Want24;
}

const std = @import("std");
// Composite locals combinations across a suspend (second-stage full coverage: nested arrays,
// optionals, pointers, error unions)
// Nested array [2][3]u32: array_type(2, array_type(3, u32)) -- the elem instruction resolves
// recursively and lazily
// ?u32: optional_type--*const u32: ptr_type--E!u32: error_union_type
const Err = error{ Bad };
z_fn worker() u32 {
    var grid: [2][3]u32 = .{ .{ 1, 2, 3 }, .{ 4, 5, 6 } };
    const opt: ?u32 = 7;
    const p: *const u32 = &grid[0][2];
    const eu: Err!u32 = 9;
    @yield();
    grid[1][1] += opt.? + p.*;
    return grid[1][1] + (eu catch 0);
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    var sig = @resume(rt);
    while (sig != 1) sig = @resume(rt);
    if (@resume(rt) != 1) @panic("ldone broken");
    // grid[1][1]=5, opt.?=7, p.*=grid[0][2]=3 -> 5+10+9(eu catch)=24
    if (rt.result != 24) @panic("want 24");
}
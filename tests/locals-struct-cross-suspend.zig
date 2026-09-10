const std = @import("std");
// Composite-type locals (struct) across a suspend (second stage: decl_val lazy declaration type
// analysis promotes the frame slot)
const Pair = struct { a: u32, b: u32 };
z_fn worker() Pair {
    var p: Pair = .{ .a = 1, .b = 2 };
    p.a += 5;
    @yield();
    p.b += 7;
    @yield();
    return p;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    var sig = @resume(rt);
    while (sig != 1) sig = @resume(rt);
    if (@resume(rt) != 1) @panic("ldone broken");
    // p.a=1+5=6, p.b=2+7=9 -- both frame slots survive their own segment
    if (rt.result.a != 6) @panic("want a=6");
    if (rt.result.b != 9) @panic("want b=9");
}
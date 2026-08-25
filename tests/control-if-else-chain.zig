const std = @import("std");
z_fn grade(s: u32) []const u8 { @yield(); return switch (s) { 0...59 => "F", 60...89 => "B", else => "A" }; }
z_fn worker(s: u32) !u8 {
    const g = z_call grade(s);
    @yield();
    return @intCast(g.len);
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{@as(u32, 75)});
    while (@resume(rt) != 1) {}
    if (try rt.result != 1) @panic("want len 1");
}

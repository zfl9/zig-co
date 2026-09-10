const std = @import("std");
pub const ztask_meta = struct {
    pub const ResultType = error{}!u8;
    pub const ResumeArg = struct {};
};
z_fn grade(s: u32) []const u8 { _ = @yield(); return switch (s) { 0...59 => "F", 60...89 => "B", else => "A" }; }
z_fn worker(s: u32) !u8 {
    const g = z_call grade(s);
    _ = @yield();
    return @intCast(g.len);
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{@as(u32, 75)});
    while (rt.state == .yielded) @resume(rt, .{});
    if ((try rt.state.done) != 1) return error.WantLen1;
}

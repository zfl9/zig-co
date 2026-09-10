const std = @import("std");
pub const ztask_meta = struct {
    pub const ResultType = u8;
    pub const ResumeArg = struct {};
};
z_fn grade(s: u32) []const u8 { _ = @yield(); return switch (s) { 0...59 => "F", 60...89 => "B", else => "A" }; }
// NOTE: vestigial ! dropped (nothing here can fail; inferred sets are rejected).
// NOTE: worker's own yield dropped (mix): grade already suspends, so the length
// still crosses a suspension point.
z_fn worker(s: u32) u8 {
    const g = z_call grade(s);
    return @intCast(g.len);
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{@as(u32, 75)});
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state.done != 1) return error.WantLen1;
}

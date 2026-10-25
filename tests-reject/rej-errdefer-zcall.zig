// error: z_call inside defer or errdefer
// Companion to rej-errdefer-suspend.zig: z_call inside an errdefer body is the second suspending
// primitive, rejected by the same AstGen depth gate (the shape is invisible to Sema: with no
// static error exit the errdefer body is never re-analyzed, so the first pass sees depth 0).
const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
var g: u32 = 0;

z_fn helper(v: u32) void {
    g += v;
    _ = @yield();
}
z_fn leaf(v: u32) error{Boom}!void {
    errdefer {
        z_call helper(v);
    }
    g += v;
    _ = @yield();
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    g = 0;
    const t = try @spawn(alloc, leaf, .{1});
    while (t.state == .yielded) @resume(t, .{});
}

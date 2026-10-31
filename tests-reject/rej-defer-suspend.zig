// error: @yield is not allowed in a defer or errdefer
// Boundary survey bnd-defer-suspend: @yield inside a defer body (a narrow-reject candidate).
// Conclusion (2026-09-05): rejected by the AstGen gate (@yield is not allowed in a defer or
// errdefer, precise location 12:13).
// Root-cause note: the Sema depth counter cannot handle this shape (a defer body is always analyzed
// first at depth 0, and re-analysis happens only at the exit point;
// with no static error exit an errdefer is never re-analyzed) -- a complete gate is only possible
// in AstGen (syntax-scope level).
// This probe becomes a permanent rejection anchor (for location and message regression).
const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
var g: u32 = 0;

zfn leaf(v: u32) void {
    defer {
        _ = @yield();
    }
    g += v;
    _ = @yield();
}
zfn comp() u32 {
    zcall leaf(1);
    return g;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    g = 0;
    const t = try @spawn(alloc, comp, .{});
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded,
    }
    @resume(t, .{});
    switch (t.state) {
        .done => |v| {
            if (v != 1) return error.BadRes;
        },
        else => return error.NotDone,
    }
}

// error: @yield is not allowed in a defer or errdefer
// Boundary survey bnd-errdefer-suspend: @yield inside an errdefer body (a narrow-reject candidate).
// Conclusion (2026-09-05): rejected by the AstGen gate (@yield is not allowed in a defer or
// errdefer, precise location 11:13) --
// the shape is never visible to Sema (no static error exit -> no re-analysis -> missed at
// first-pass depth 0), so a real fix can only live in AstGen.
// This probe becomes a permanent rejection anchor.
const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
var g: u32 = 0;

zfn leaf(v: u32) error{Boom}!void {
    errdefer {
        _ = @yield();
    }
    g += v;
    _ = @yield();
}
zfn comp() u32 {
    zcall leaf(1) catch {};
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

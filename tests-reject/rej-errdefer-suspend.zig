// error: @yield is not allowed in a defer or errdefer
// A `@yield` inside an errdefer body is rejected by the AstGen gate at the `@yield` location. Sema
// never sees the body with an error-exit depth above 0, so the gate lives at AstGen.
const std = @import("std");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
var g: u32 = 0;

zfn leaf(v: u32) error{Boom}!void {
    errdefer {
        @yield();
    }
    g += v;
    @yield();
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
    @resume(t, {});
    switch (t.state) {
        .done => |v| {
            if (v != 1) return error.BadRes;
        },
        else => return error.NotDone,
    }
}

// error: @yield is not allowed in a defer or errdefer
// A `@yield` inside a defer body is rejected by the AstGen gate at the `@yield` location. The gate
// lives at AstGen because Sema's depth counter cannot cover this shape: a defer body is analyzed at
// depth 0 and only re-analyzed at a static error exit, so a defer that never exits statically would
// escape.
const std = @import("std");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
var g: u32 = 0;

zfn leaf(v: u32) void {
    defer {
        @yield();
    }
    g += v;
    @yield();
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
    @resume(t, {});
    switch (t.state) {
        .done => |v| {
            if (v != 1) return error.BadRes;
        },
        else => return error.NotDone,
    }
}

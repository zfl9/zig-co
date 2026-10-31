// error: zcall: expected 0 arguments, found 1
// A namespace-qualified zcall with the wrong argument count. The user-side count is the one the
// message must show: the zfn's machine signature carries three hidden parameters (task, frame,
// result) that the pass backfills, and counting those would report a number the program never wrote.
// This is the field path, which measures a consumed receiver on both sides; the direct path's
// counterpart is rej-zcall-arg-extra.zig.
const std = @import("std");
const ns = struct {
    zfn leaf() void {
        _ = @yield();
    }
};
zfn comp() void {
    zcall ns.leaf(1);
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const t = try @spawn(gpa.allocator(), comp, .{});
    _ = t;
}

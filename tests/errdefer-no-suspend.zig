// Boundary survey bnd-errdefer-no-suspend: an errdefer present but never fired, coexisting with zcall.
// Conclusion (2026-09-05 run): PASS (with no error path the errdefer leaves nothing behind; g==1
// proves it did not run spuriously).
const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
var g: u32 = 0;

zfn leaf(v: u32) void {
    g += v;
    _ = @yield();
}
zfn comp() u32 {
    errdefer g += 5000;
    zcall leaf(1);
    return g;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    g = 0;
    const t = try @spawn(alloc, comp, .{});
    defer settle_and_free(t, alloc);
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded,
    }
    @resume(t, .{});
    switch (t.state) {
        .done => |v| {
            if (v != 1) return error.BadRes;
            if (g != 1) return error.ErrdeferRan;
        },
        else => return error.NotDone,
    }
}

// Boundary survey bnd-struct-cross: a const struct surviving across zcall, with fields read across segments.
// Conclusion (2026-09-05 run): PASS -- const aggregate field access does not create a cross-block
// value edge (straight through as of now),
// done payload == 7 (hand-computed value confirmed by the run). This behavior must hold at
// keep-body rewrite time (a regression anchor).
const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
var g: u32 = 0;

const Pt = struct { x: u32, y: u32 };

zfn leaf(v: u32) void {
    g += v;
    _ = @yield();
}
zfn comp() u32 {
    const p = Pt{ .x = 3, .y = 4 };
    zcall leaf(p.x);
    return p.x + p.y;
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
            if (v != 7) return error.BadRes;
        },
        else => return error.NotDone,
    }
}

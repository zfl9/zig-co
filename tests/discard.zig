// Boundary survey bnd-discard: a non-void zcall result is discarded (_ =); the suspend semantics
// must survive.
// Conclusion (2026-09-05 run): PASS -- a pseudo-instruction with no use still emits drive (the side effect
// g==21 happens),
// done payload == 21 (hand-computed value confirmed by the run). At keep-body split time a use-free
// point must still be split (for the suspend alone).
const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
var g: u32 = 0;

zfn child(v: u32) u32 {
    g += v;
    _ = @yield();
    return v * 2;
}
zfn comp() u32 {
    _ = zcall child(21);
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
            if (v != 21) return error.BadRes;
        },
        else => return error.NotDone,
    }
}

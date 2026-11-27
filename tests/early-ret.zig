// Boundary survey bnd-early-ret: an early return before the suspend point.
// Expect (flatten status quo): REJECT (cond_br lands in the deny-list, whole-function TODO).
// Target (keep-body): PASS, RUN=0 (c=false -> 999; c=true -> g==1 after leaf); both paths are exercised.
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
zfn comp(c: bool) u32 {
    if (!c) return 999;
    zcall leaf(1);
    return g;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    g = 0;
    const t1 = try @spawn(alloc, comp, .{false});
    defer settle_and_free(t1, alloc);
    switch (t1.state) {
        .done => |v| {
            if (v != 999) return error.BadEarly;
        },
        else => return error.NotDoneEarly,
    }
    const t2 = try @spawn(alloc, comp, .{true});
    defer settle_and_free(t2, alloc);
    switch (t2.state) {
        .yielded => {},
        else => return error.NotYielded,
    }
    @resume(t2, .{});
    switch (t2.state) {
        .done => |v| {
            if (v != 1) return error.BadRes;
        },
        else => return error.NotDone,
    }
}

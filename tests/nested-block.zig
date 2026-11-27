// Boundary survey bnd-nested-block: zcall inside a label block plus a break with a value, used
// across segments.
// Expect (flatten status quo): REJECT (block lands in the deny-list, whole-function TODO).
// Target (keep-body): PASS, RUN=0 (r==2, g==11 -> done payload == 13, hand-computed, pending run
// verification).
const std = @import("std");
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
    const r = blk: {
        zcall leaf(1);
        break :blk g * 2;
    };
    zcall leaf(10);
    return r + g; // r=2, g=11 -> 13
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    g = 0;
    const t = try @spawn(alloc, comp, .{});
    defer t.free(alloc);
    var k: u32 = 0;
    while (k < 2) : (k += 1) {
        switch (t.state) {
            .yielded => {},
            else => return error.NotYielded,
        }
        @resume(t, .{});
    }
    switch (t.state) {
        .done => |v| {
            if (v != 13) return error.BadRes;
        },
        else => return error.NotDone,
    }
}

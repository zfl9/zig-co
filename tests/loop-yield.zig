// Boundary survey bnd-loop-yield: zcall inside a while plus a counter/accumulator across segments.
// Expect (flatten status quo): REJECT (loop + var-alloc across blocks, whole-function TODO).
// Target (keep-body): PASS, RUN=0 (with n=3 done payload == 6, hand-computed, pending run
// verification; var i/acc go by promotion).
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
zfn comp(n: u32) u32 {
    var i: u32 = 0;
    var acc: u32 = 0;
    while (i < n) : (i += 1) {
        zcall leaf(1);
        acc += g;
    }
    return acc; // n=3: g=1,2,3 -> acc=6
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    g = 0;
    const t = try @spawn(alloc, comp, .{3});
    defer t.free(alloc);
    var k: u32 = 0;
    while (k < 3) : (k += 1) {
        switch (t.state) {
            .yielded => {},
            else => return error.NotYielded,
        }
        @resume(t, .{});
    }
    switch (t.state) {
        .done => |v| {
            if (v != 6) return error.BadRes;
        },
        else => return error.NotDone,
    }
}

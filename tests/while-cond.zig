// Boundary survey bnd-while-cond: a zcall result used directly as the while condition (a loop
// condition-bit consumer).
// Expect (flatten status quo): REJECT (loop + cond_br, a double deny, whole-function TODO).
// Target (keep-body): PASS, RUN=0 (g: 0->10->20->30 then stop -> done payload == 30, hand-computed,
// pending run verification).
const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
var g: u32 = 0;

zfn more() bool {
    const r = g < 30;
    @yield();
    return r;
}
zfn bump() void {
    g += 10;
    @yield();
}
zfn comp() u32 {
    while (zcall more()) {
        zcall bump();
    }
    return g;
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    g = 0;
    const t = try @spawn(alloc, comp, .{});
    defer t.free(alloc);
    var k: u32 = 0;
    while (k < 7) : (k += 1) {
        switch (t.state) {
            .yielded => {},
            else => return error.NotYielded,
        }
        @resume(t, {});
    }
    switch (t.state) {
        .done => |v| {
            if (v != 30) return error.BadRes;
        },
        else => return error.NotDone,
    }
}

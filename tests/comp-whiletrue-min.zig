// 1b-5a lead case, minimal while(true): a single zcall directly in the loop body plus an
// iteration-cap early exit (k framing already proven).
// Expect: PASS (k=2: on entry it runs two z_calls straight through (yield x2) then done, g==2).
const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = void;
    pub const ResumeArg = void;
};
var g: u32 = 0;

zfn leaf(v: u32) void {
    g += v;
    @yield();
}
zfn comp() void {
    var k: u32 = 0;
    while (true) {
        if (k >= 2) break;
        zcall leaf(1);
        k += 1;
    }
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    g = 0;
    const t = try @spawn(alloc, comp, .{});
    defer settle_and_free(t, alloc);
    @resume(t, {});
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded1,
    }
    @resume(t, {});
    switch (t.state) {
        .done => {},
        else => return error.NotDone,
    }
    if (g != 2) return error.BadG;
}

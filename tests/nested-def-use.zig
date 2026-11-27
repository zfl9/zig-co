// Boundary survey bnd-nested-def-use: an ordinary SSA value defined before the yield in a loop body,
// consumed after the yield by a deeply nested use point inside a container (a switch arm).
// Pairs with bnd-event-loop (where the yield value is consumed by a deep use point): this one is
// the same positioning for a general def.
// Expect (status quo): REJECT or silently swallowed (the general def candidate loop still looks
// users up as direct members).
// Target: PASS, RUN=0 (tick 5 + tick 7 + stop -> done payload == 47, hand-computed below).
//   iteration 1 base=1, tick 5 -> n=5*1=5
//   iteration 2 base=6, tick 7 -> n=5+7*6=47
//   iteration 3 base=48, stop -> return 47
const std = @import("std");
const Heap = @import("lib/Heap.zig");
const Ev = union(enum) { tick: u32, stop: void };
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = Ev;
};

zfn loop() u32 {
    var n: u32 = 0;
    while (true) {
        const base: u32 = n + 1;
        switch (@yield()) {
            .tick => |v| n += v * base,
            .stop => return n,
        }
    }
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const t = try @spawn(alloc, loop, .{});
    defer t.free(alloc);
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded1,
    }
    @resume(t, .{ .tick = 5 });
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded2,
    }
    @resume(t, .{ .tick = 7 });
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded3,
    }
    @resume(t, .{ .stop = {} });
    switch (t.state) {
        .done => |v| {
            if (v != 47) return error.BadRes;
        },
        else => return error.NotDone,
    }
}

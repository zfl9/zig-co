// Boundary survey bnd-event-loop: the ultimate target shape, a while(true)+switch(@yield()) event loop.
// Expect (flatten status quo): REJECT (loop + switch + cross-segment var, a threefold deny,
// whole-function TODO).
// Target (keep-body): PASS, RUN=0 (tick 5 + tick 7 + stop -> done payload == 12, hand-computed,
// pending run verification).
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
        switch (@yield()) {
            .tick => |v| n += v,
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
            if (v != 12) return error.BadRes;
        },
        else => return error.NotDone,
    }
}

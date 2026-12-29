// A `while (true)` loop switching on `@yield()` values, with an accumulator crossing suspends:
// ticks 5 and 7 then stop -> done payload 12.
const std = @import("std");
const Heap = @import("lib/Heap.zig");
const Ev = union(enum) { tick: u32, stop: void };
pub const ZContext = struct {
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
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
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

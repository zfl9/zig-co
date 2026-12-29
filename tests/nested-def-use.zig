// An ordinary value defined before a yield in a loop body and consumed after the yield inside a
// nested switch arm. Resume ticks 5 and 7 then stop -> done payload 47:
//   iteration 1: base=1, tick 5 -> n=5
//   iteration 2: base=6, tick 7 -> n=47
//   iteration 3: base=48, stop -> return 47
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
        const base: u32 = n + 1;
        switch (@yield()) {
            .tick => |v| n += v * base,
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
            if (v != 47) return error.BadRes;
        },
        else => return error.NotDone,
    }
}

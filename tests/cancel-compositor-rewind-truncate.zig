// Cancel rewind for a compositor: `zcall leafA() -> zcall leafB(100)`. The first drive yields
// (g = 1), then `@cancel` lets leafA finish its tail on resume (g = 11) before the done join sees
// canceling and returns `.done`; leafB never runs and the task ends `.canceled`.
const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
var g: u32 = 0;

zfn leafA() void {
    g = g + 1;
    @yield();
    g = g + 10;
}
zfn leafB(v: u32) void {
    g = g + v;
    @yield();
    g = g + 1000;
}
zfn compositor() u32 {
    zcall leafA(); // g: 1 -> 11 (done then rewind after the cancel drive)
    zcall leafB(100); // never runs (rewind truncation)
    return 999; // never runs
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    g = 0;
    const t = try @spawn(heap.allocator(), compositor, .{});
    defer settle_and_free(t, heap.allocator());
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded1,
    }
    if (g != 1) return error.WrongSeg1;
    @cancel(t, {});
    if (g != 11) return error.NotRewound; // the leafA tail ran, but leafB did not
    switch (t.state) {
        .canceled => {},
        else => return error.NotCanceled,
    }
}

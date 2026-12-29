const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
// A comptime condition selects the branch before a suspend; each branch assigns an initial value,
// yields, then accumulates: true -> 11, false -> 22.
zfn worker(comptime do_cancel: bool) u32 {
    var v: u32 = 0;
    if (comptime do_cancel) {
        v = 1;
        @yield();
        v += 10;
    } else {
        v = 2;
        @yield();
        v += 20;
    }
    return v;
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const a = heap.allocator();
    const t1 = try @spawn(a, worker, .{true});
    defer t1.free(a);
    while (t1.state == .yielded) @resume(t1, {});
    if (t1.state.done != 11) return error.ComptimeTrueFail;
    const t2 = try @spawn(a, worker, .{false});
    defer t2.free(a);
    while (t2.state == .yielded) @resume(t2, {});
    if (t2.state.done != 22) return error.ComptimeFalseFail;
    std.debug.print("ok cancel-comptime-cond: 11/22\n", .{});
}

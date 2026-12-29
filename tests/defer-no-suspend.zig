// A `defer` with no suspend inside it coexisting with zcall: the done payload is 1 and g == 10001
// after the defer runs.
const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
var g: u32 = 0;

zfn leaf(v: u32) void {
    g += v;
    @yield();
}
zfn compositor() u32 {
    defer {
        g += 10000;
    }
    zcall leaf(1);
    return g; // 1; g==10001 after the defer
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    g = 0;
    const t = try @spawn(alloc, compositor, .{});
    defer settle_and_free(t, alloc);
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded,
    }
    @resume(t, {});
    switch (t.state) {
        .done => |v| {
            if (v != 1) return error.BadRes;
            if (g != 10001) return error.DeferNotRun;
        },
        else => return error.NotDone,
    }
}

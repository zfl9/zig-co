// A compositor with a user parameter forwards it to a zcall leaf; the leaf writes g == 42 after
// completion, proving the parameter chain from the compositor frame to the leaf frame.
const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const ResumeArg = void;
};

var g: u32 = 0;

zfn leaf(a: u32) void {
    g = a + 1;
    @yield();
    g = a + 2;
}

zfn compositor(x: u32) void {
    zcall leaf(x);
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const t = try @spawn(heap.allocator(), compositor, .{@as(u32, 41)});
    defer settle_and_free(t, heap.allocator());
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded,
    }
    if (g != 42) return error.ParamLost;
    @resume(t, {});
    switch (t.state) {
        .done => {},
        else => return error.NotDone,
    }
    if (g != 43) return error.ParamLost2;
}

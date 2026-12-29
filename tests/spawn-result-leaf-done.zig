// A non-void leaf with an argument and a suspend, spawned and driven to `.done`: the spawned call
// writes `out` through a frame slot before yielding, and the result 7 returns through the
// resume-triggered done path.
const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn root(out: *u32) u32 {
    out.* = 99;
    @yield();
    return 7;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    var out: u32 = 0;
    const t = try @spawn(heap.allocator(), root, .{&out});
    defer settle_and_free(t, heap.allocator());
    if (out != 99) return error.BadOut;
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded,
    }
    @resume(t, {});
    switch (t.state) {
        .done => |v| {
            if (v != 7) return error.BadResult;
        },
        else => return error.NotDone,
    }
}

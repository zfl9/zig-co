// T3c2 nested compositor pure forwarding: outer zcall inner zcall leaf (no ordinary statements).
// Observable: the leaf yields twice; three main resumes sink and float level by level.
// Expect: link succeeds, RUN=0.
const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const ResumeArg = void;
};

var g: u32 = 0;

zfn leaf() void {
    g = 1;
    @yield();
    g = 3;
    @yield();
}

zfn inner() void {
    zcall leaf();
}

zfn outer() void {
    zcall inner();
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const t = try @spawn(heap.allocator(), outer, .{});
    defer settle_and_free(t, heap.allocator());
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded,
    }
    if (g != 1) return error.WrongSeg1;
    @resume(t, {});
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded2,
    }
    if (g != 3) return error.WrongSeg2;
    @resume(t, {});
    switch (t.state) {
        .done => {},
        else => return error.NotDone,
    }
}

// Nested compositor with tail code: outer zcall inner(comp) zcall leaf; inner/outer each have
// tail code g=5/6.
// Observable: the leaf yields twice; three main resumes sink and float level by level, with global
// g tracing segment order.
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
    g = 5;
}

zfn outer() void {
    zcall inner();
    g = 6;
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
    if (g != 3) return error.WrongSeg2; // leaf second segment
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded2,
    }
    @resume(t, {});
    if (g != 6) return error.WrongSeg3; // full chain done: leaf done -> inner tail -> outer tail
    switch (t.state) {
        .done => {},
        else => return error.NotDone,
    }
}

// One zcall in each `if` arm plus a constant tail return (no tail call site or tail pure segment;
// g asserts arm execution): both paths return 42, with g = 1 or 10.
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
zfn compositor(c: bool) u32 {
    if (c) {
        zcall leaf(1);
    } else {
        zcall leaf(10);
    }
    return 42;
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    g = 0;
    {
        const t = try @spawn(alloc, compositor, .{true});
        defer settle_and_free(t, alloc);
        switch (t.state) {
            .yielded => {},
            else => return error.NotYielded1,
        }
        @resume(t, {});
        switch (t.state) {
            .done => |v| {
                if (v != 42) return error.BadRes1;
            },
            else => return error.NotDone1,
        }
        if (g != 1) return error.ValueMismatch;
    }
    g = 0;
    {
        const t = try @spawn(alloc, compositor, .{false});
        defer settle_and_free(t, alloc);
        switch (t.state) {
            .yielded => {},
            else => return error.NotYielded2,
        }
        @resume(t, {});
        switch (t.state) {
            .done => |v| {
                if (v != 42) return error.BadRes2;
            },
            else => return error.NotDone2,
        }
        if (g != 10) return error.ValueMismatch;
    }
}

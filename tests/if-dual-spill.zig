// Both arms of an `if` suspend once plus a cross-suspend spill. Expect v = 5 -> 112 and v = 0 ->
// 203.
const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
var g: u32 = 0;

zfn leaf(v: u32) u32 {
    const x = v + 1;
    if (v > 0) {
        g += x;
        @yield();
        g += 100;
    } else {
        g += x * 2;
        @yield();
        g += 200;
    }
    return x + g;
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    g = 0;
    const t1 = try @spawn(alloc, leaf, .{5});
    defer settle_and_free(t1, alloc);
    switch (t1.state) {
        .yielded => {},
        else => return error.NotYielded1,
    }
    @resume(t1, {});
    switch (t1.state) {
        .done => |rv| {
            if (rv != 112) return error.BadTrue;
        },
        else => return error.NotDone1,
    }
    g = 0;
    const t2 = try @spawn(alloc, leaf, .{0});
    defer settle_and_free(t2, alloc);
    switch (t2.state) {
        .yielded => {},
        else => return error.NotYielded2,
    }
    @resume(t2, {});
    switch (t2.state) {
        .done => |rv| {
            if (rv != 203) return error.BadFalse;
        },
        else => return error.NotDone2,
    }
}

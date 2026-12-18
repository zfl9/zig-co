// A runtime one-variant union produced by an if-expression and consumed after a suspension. Expect: 1.
// The value-carrying block materializes a zero-width `z_label(One)`; its branch argument is the
// union's unique value constant and the consumer resolves the one value.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

const One = union(enum) { only: void };

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

fn take(_: One) u32 {
    return 1;
}

zfn worker(flag: bool) u32 {
    var u: One = .only;
    if (flag) u = .only;
    const b = if (flag) u else u;
    @yield();
    return take(b);
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const a = heap.allocator();
    const t = try @spawn(a, worker, .{true});
    defer t.free(a);
    while (t.state == .yielded) @resume(t, {});
    switch (t.state) {
        .done => |v| if (v != 1) return error.BadResult,
        else => return error.NotDone,
    }
}

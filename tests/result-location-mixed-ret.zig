// One composite return path builds a struct literal through the result-location placeholder, while
// another returns a local value (`.ret`) in the same zfn. Both paths must deliver the same Pair
// through one call site while the shared result-location slot is used only where needed.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

const Pair = struct { a: u32, b: u32 };

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn maybe(cond: bool) Pair {
    _ = @yield();
    if (cond) {
        return .{ .a = 1, .b = 2 };
    }
    const p: Pair = .{ .a = 3, .b = 4 };
    return p;
}

zfn worker(cond: bool) u32 {
    const p = zcall maybe(cond);
    return p.a * 10 + p.b;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    {
        const t = try @spawn(heap.allocator(), worker, .{true});
        defer t.free(heap.allocator());
        while (t.state == .yielded) @resume(t, {});
        if (t.state != .done) return error.NotDone;
        if (t.state.done != 12) return error.BadLiteralPath;
    }
    {
        const t = try @spawn(heap.allocator(), worker, .{false});
        defer t.free(heap.allocator());
        while (t.state == .yielded) @resume(t, {});
        if (t.state != .done) return error.NotDone;
        if (t.state.done != 34) return error.BadLocalPath;
    }
}

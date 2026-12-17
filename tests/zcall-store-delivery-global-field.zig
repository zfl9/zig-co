// A `zcall` result stored into a field of a global struct. Expect: 42.
//
// The callee writes the caller-side `.stack` result slot (`stack=1`), and the source store performs
// the global field write in the caller tail. Contrast `tests/zcall-store-delivery-global-target.zig`
// (stores into the global itself) and `...-derived-field.zig` (local struct field).
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

const Counter = struct { hits: u32, note: u32 };
var g: Counter = .{ .hits = 0, .note = 0 };

zfn idx(v: u32) u32 {
    @yield();
    return v;
}

zfn store_global_field() u32 {
    g.hits = zcall idx(42);
    return g.hits;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    {
        const t = try @spawn(heap.allocator(), store_global_field, .{});
        defer t.free(heap.allocator());
        while (t.state == .yielded) @resume(t, {});
        if (t.state != .done) return error.NotDone;
        if (t.state.done != 42) return error.BadResult;
        if (g.hits != 42) return error.BadStore;
        if (g.note != 0) return error.WrongField;
    }
    // The same shape one task later, with the global reset: a constant address has nothing that
    // changes between drives, so the second delivery must land on the same field.
    g = .{ .hits = 0, .note = 0 };
    {
        const t = try @spawn(heap.allocator(), store_global_field, .{});
        defer t.free(heap.allocator());
        while (t.state == .yielded) @resume(t, {});
        if (t.state != .done) return error.NotDone;
        if (g.hits != 42) return error.BadStoreAgain;
    }
}

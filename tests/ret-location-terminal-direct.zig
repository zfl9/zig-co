// A composite return whose only `ret_ptr` writes happen after the body's last suspension: the
// result location stays direct (no frame slot, no terminal copy), and the callee writes the
// caller's hidden result location through the per-drive prologue pointer. Expect Pair{5, 6}.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

const Pair = struct { a: u32, b: u32 };

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn make() Pair {
    @yield();
    return .{ .a = 5, .b = 6 };
}

zfn worker() u32 {
    const p = zcall make();
    return p.a * 10 + p.b;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const t = try @spawn(heap.allocator(), worker, .{});
    defer t.free(heap.allocator());
    while (t.state == .yielded) @resume(t, {});
    if (t.state != .done) return error.NotDone;
    if (t.state.done != 56) return error.ValueMismatch;
}

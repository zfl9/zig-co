// Internal compositor zfn early-writes `.a` into its own frame result slot before a nested zcall
// child suspends, copies it at terminal ret_load, and is itself called through a zcall from root.
// Expected Pair{7, 35}; this pins internal-zfn partial result delivery across a nested zcall
// suspension while root carries a nonzero ResumeArg.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

const Pair = struct { a: u32, b: u32 };

pub const ZContext = struct {
    pub const Result = Pair;
    pub const ResumeArg = u32;
};

zfn inner() u32 {
    _ = @yield();
    return 35;
}

zfn early() Pair {
    return .{ .a = 7, .b = zcall inner() };
}

zfn root() Pair {
    // `@as` identity keeps the real z_call shell around the internal compositor.
    return @as(Pair, zcall early());
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const t = try @spawn(alloc, root, .{});
    defer t.free(alloc);
    if (t.state != .yielded) return error.NotYielded;
    @resume(t, 22);
    if (t.state != .done) return error.NotDone;
    if (t.state.done.a != 7) @panic("internal compositor early field lost");
    if (t.state.done.b != 35) @panic("internal compositor returned field mismatch");
}

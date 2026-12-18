// Internal leaf zfn early-writes `.a` through ret_ptr before @yield and copies its frame result
// slot to the hidden result at terminal ret_load; root consumes the zcall result via a direct
// return (caller-result delegation) while root's nonzero ResumeArg is written through the task
// state on resume. Expected Pair{7, 57} for v = 35 and resume arg 22.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

const Pair = struct { a: u32, b: u32 };

pub const ZContext = struct {
    pub const Result = Pair;
    pub const ResumeArg = u32;
};

zfn early(v: u32) Pair {
    return .{ .a = 7, .b = blk: {
        const r = @yield();
        break :blk r + v;
    } };
}

zfn root(v: u32) Pair {
    // `@as` identity keeps a real z_call site rather than Sema's source-level tail inline.
    return @as(Pair, zcall early(v));
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const t = try @spawn(alloc, root, .{35});
    defer t.free(alloc);
    if (t.state != .yielded) return error.NotYielded;
    @resume(t, 22);
    if (t.state != .done) return error.NotDone;
    if (t.state.done.a != 7) @panic("internal early field lost");
    if (t.state.done.b != 57) @panic("internal returned field mismatch");
}

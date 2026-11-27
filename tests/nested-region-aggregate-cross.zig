const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

const Pair = struct { a: u32, b: u32 };

zfn leaf() u32 {
    _ = @yield();
    return 5;
}

// A mutable aggregate local defined inside a nested region (a loop body) and
// read after the suspension raised in the same region. This pins a non-scalar value crossing
// a suspension inside a nested region (the aggregate half of the non-scalar coverage):
// the classifier that used to stand on that boundary belonged to the retired leaf emitter,
// so whether the flat CFG path admits the shape is what this file measures. What makes it a
// shape of its own rather than another scalar crossing: the store and the reload must be placed
// inside the region's own body, and the value is an aggregate, so the slot is a two-field struct
// rather than a word. `pair.b *= 2` keeps the local a real alloc (a never-mutated `var` is an
// upstream error, and a `const` would test the SSA spill path instead of the promotion path).
// Expected: PASS with done == 30.
zfn worker() u32 {
    var total: u32 = 0;
    var i: u32 = 0;
    while (i < 3) : (i += 1) {
        var pair = Pair{ .a = i, .b = i + 1 };
        pair.b *= 2;
        const v = zcall leaf();
        total += pair.a + pair.b + v;
    }
    return total;
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const task = try @spawn(alloc, worker, .{});
    defer task.free(alloc);
    // Re-driving a done task is UB, so drive exactly to completion.
    while (task.state == .yielded) @resume(task, .{});
    if (task.state.done != 30) {
        std.debug.print("got {d}\n", .{task.state.done});
        return error.Want30;
    }
    std.debug.print("ok {d}\n", .{task.state.done});
}

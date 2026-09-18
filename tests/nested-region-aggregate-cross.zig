const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};

const Pair = struct { a: u32, b: u32 };

z_fn leaf() u32 {
    _ = @yield();
    return 5;
}

// Probe (2026-09-18): a mutable aggregate local defined inside a nested region (a loop body) and
// read after the suspension raised in the same region. This is the remaining half of item 24 --
// the ledger calls it "nested region aggregate values" and defers it as a separate evaluation --
// but the classifier that used to stand on that boundary belonged to the leaf emitter that L2d
// retired, so whether the flat CFG path admits the shape has never been measured. What makes it a
// shape of its own rather than another scalar crossing: the store and the reload must be placed
// inside the region's own body, and the value is an aggregate, so the slot is a two-field struct
// rather than a word. `pair.b *= 2` keeps the local a real alloc (a never-mutated `var` is an
// upstream error, and a `const` would test the SSA spill path instead of the promotion path).
// Expected: PASS with done == 30.
z_fn worker() u32 {
    var total: u32 = 0;
    var i: u32 = 0;
    while (i < 3) : (i += 1) {
        var pair = Pair{ .a = i, .b = i + 1 };
        pair.b *= 2;
        const v = z_call leaf();
        total += pair.a + pair.b + v;
    }
    return total;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    // Re-driving a done task is UB, so drive exactly to completion.
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state.done != 30) {
        std.debug.print("got {d}\n", .{rt.state.done});
        return error.Want30;
    }
    std.debug.print("ok {d}\n", .{rt.state.done});
}

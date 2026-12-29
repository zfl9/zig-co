// A zero-width `zcall` result has no slot and no spill record entry: `Sema.resolveValue` folds
// every runtime consumer to the type's one value before the pass sees the body, so the definition
// has no readers. `SpillAnalysis` finds no reader to ask `crossesSuspend` about and never appends
// it to `SpillRecord.defs`; call-result, register-value, and locals placement stay silent as well.
// The callee still drives once. The `struct {}` result makes the type zero-width while keeping the
// `zcall` a suspend point. Expect done with 9.
const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");

const U = struct {};

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = u32;
};

zfn callee() U {
    _ = @yield();
    return .{};
}

zfn probe(v: u32) u32 {
    const e = zcall callee();
    // A discard is the strongest form of "no reader": the value is named once and consumed by
    // nothing. Any reader the pass did find here would have to be one `Sema` had already folded.
    _ = e;
    return v;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const t = try @spawn(alloc, probe, .{9});
    defer settle_and_free(t, alloc);
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded,
    }
    @resume(t, @as(u32, 0));
    switch (t.state) {
        .done => |value| if (value != 9) return error.Want9,
        else => return error.NotDone,
    }
}

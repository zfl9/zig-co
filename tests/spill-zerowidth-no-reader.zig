// A zero-width `zcall` result, which the spill record must never park: the definition has no reader
// that could cross a suspension, so no slot is reserved and the plan never holds it.
//
// `Sema.resolveValue` returns the type's one possible value for any ref whose type has one
// (`Sema.zig`, "Return the Value corresponding to a given AIR ref, or null if it refers to a runtime
// value"), so every runtime consumer of a zero-width operand is folded away before the pass sees the
// body. What survives is the definition itself and no users at all. That is the fact this case
// pins: `SpillAnalysis.analyze` walks the definition, finds no reader to ask `crossesSuspend` about, and
// therefore never appends it to `SpillRecord.defs`. A contradictory reader would take the recorded
// `spill-zero-width` refusal at that admission point, so the prologue never has to ask again.
//
// Three placements have to stay silent for this shape, and each for its own reason:
//
//   * `call-result-placement` does not count it -- `analyzeCallSites` diverts a result with no
//     runtime bits to `call_result_zero_width` before any placement is decided, so the value is neither
//     direct nor stack nor frame;
//   * `register-value-placement` does not count it either -- its denominator is
//     `SpillRecord.register_count`, which counts only definitions with runtime bits;
//   * `locals-placement.frame` does not grow, because no slot was appended for it.
//
// The one thing that does happen is the value path: `serveZeroWidthReads` points every reader at the
// type's one value. Here there are no readers, so the call simply drives its callee and the pass
// records nothing. A slot reserved for this definition would be a frame field no instruction reads.
//
// The `struct {}` result is what makes the type zero-width while keeping the `zcall` a suspend
// point: `U` has one possible value and no representation, so `hasRuntimeBitsSema` is false and
// `singleValueRef` answers with the interned `{}`. Expect: done with 9.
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

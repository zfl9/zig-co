// Booked bug: `p.* = zcall leaf()` silently stores nothing, so both the caller's read-back and the
// destination hold their pre-call value (`done=0 x=0`, expected `done=42 x=42`).
//
// Same mechanism as `store-filled-local.zig`, with a destination the prologue cannot stabilize: `p`
// is a user parameter, so its `.arg` instruction stays in the body (the backend needs the parameter
// index) but carries no value -- `airArg` lowers a user argument to `undef`. The all-uses sweep in
// `rewriteStorage` only runs when a parameter has a prologue load, and `readerIsEmitted` skips the
// `store_filled` store, so no prologue load is requested: `deliveryPtr` hands the child the
// original `.arg` as the result location, and the child's write goes into `undef`.
//
// The failure is silent -- no diagnostics, no verifier complaint: `checkEmittedBody` checks that a
// definition is *visible*, and a parameter's `.arg` is emitted (for the backend's parameter
// numbering) even though its value is `undef`. Visibility is not the same question as "carries a
// value", which is why this shape passes every structural check and still stores nothing.
//
// Expected disposition: same fix as `store-filled-local.zig`; this case is the one that proves the
// repair has to ask whether the destination *has a value* post-resume, not just whether it is
// defined.
//
// Reproduce: ./work/run-bug.sh store-filled-param
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

zfn idx(v: u32) u32 {
    _ = @yield();
    return v;
}

zfn store_param(p: *u32) u32 {
    p.* = zcall idx(42);
    return p.*;
}

pub fn main() !void {
    var gpa: std.heap.GeneralPurposeAllocator(.{}) = .{};
    var x: u32 = 0;
    const t = try @spawn(gpa.allocator(), store_param, .{&x});
    while (t.state == .yielded) @resume(t, .{});
    if (t.state != .done) return error.NotDone;
    if (t.state.done != 42) return error.BadResult;
    if (x != 42) return error.BadStore;
}

// A `zcall` result whose only consumer is a store through a parameter: the child writes a
// caller-side slot and the store copies it to `p.*`. Expect: 42.
//
// A store delivery is admitted only when its destination survives the resume (see
// `storeDestinationSurvivesResume`), because the delivery reads that destination *after* the call
// site's continuation label. A parameter's `.arg` is laid down in the body -- the backend needs the
// ordinal -- but `airArg` lowers it to `undef`, so it carries no address on either side of the
// suspension. This is the `direct=0 stack=1` reading, and the value assertion is what makes it a
// pin: a repair that admitted the shape again would run without a diagnostic.
//
// Contrast `tests/zcall-store-delivery-prologue-stable.zig`, where the destination is a frame slot
// the entry zone derives and the placement stays `direct=1`. The parameter case is registered in
// `docs/open-issues.md`: its load *could* be prologue-stable when `rewriteStorage` places it in the
// prologue, but that placement is decided after this admission, so it is not reachable today.
// Expect: 42.
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

zfn idx(v: u32) u32 {
    _ = @yield();
    return v;
}

zfn store_through_param(p: *u32) u32 {
    p.* = zcall idx(42);
    return p.*;
}

pub fn main() !void {
    var gpa: std.heap.GeneralPurposeAllocator(.{}) = .{};
    var x: u32 = 0;
    const t = try @spawn(gpa.allocator(), store_through_param, .{&x});
    while (t.state == .yielded) @resume(t, .{});
    if (t.state != .done) return error.NotDone;
    if (t.state.done != 42) return error.BadResult;
    if (x != 42) return error.BadStore;
}

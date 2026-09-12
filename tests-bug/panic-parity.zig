// Booked product bug (ledger group G7, 2026-09-12): behavior parity between @panic in a z_fn
// and @panic in a plain fn (probe name: bnd-panic-parity). A plain fn with the same tail
// compiles and panics at run time, and the conditional form is green
// (tests/panic-zfn-safe.zig), so rejecting this shape surprises the user.
// Symptom: the noreturn tail (.unreach) is not in the leaf shape gate's terminating-tag
// whitelist (ret/ret_safe/cond_br/switch_br/loop), so the pass declines with zero mutation
// and the surviving z_yield marker reaches the codegen backstop (whole-function TODO); the
// declined leaf also dropped its frame keys, which strands the caller's z_call.
// Target (least surprise): fatal noreturn exactly like a plain-fn panic, graduating through a
// child-process exit-code comparison harness (panic cannot be a PASS verdict).
const std = @import("std");
pub const ztask_meta = struct { pub const ResultType = u32; pub const ResumeArg = struct {}; };

z_fn comp() u32 {
    _ = @yield();
    @panic("boom");
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const t = try @spawn(alloc, comp, .{});
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded,
    }
    @resume(t, .{});
    return error.ShouldHavePanicked;
}

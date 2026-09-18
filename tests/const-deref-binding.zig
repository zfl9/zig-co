// A pointer deref bound to a const inside a z_fn across a suspend (`const v = p.*` with p from
// @ptrCast). The chain descent must tell a first-order load (slot read) apart from a second-order
// load (deref of a value): the V75 fix made the const-binding path descend one childType level
// instead of taking the root slot type as the value's type (the old symptom was "expected '*u8',
// found 'u8'", plain-fn semantics were already correct). The direct-deref spelling is covered by
// tests/ptrcast-cross.zig. Promoted from the G2 inbox: the marker was missing, so spec 1.1's
// must-contain rule masked the capability this case is about.
// The result is asserted: the pilot original only printed it (see docs/zpass-open-issues.md 4.4).
const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
z_fn job() u32 {
    var x: u32 = 0x1234;
    const p: *u8 = @as(*u8, @ptrCast(&x));
    // Spec 1.1 wants a z element; the marker also makes this a cross-suspend const binding,
    // which is the shape the case is about.
    _ = @yield();
    const v = p.*;
    return v;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    // No yield: already done if it compiles (re-driving done is UB).
    while (rt.state == .yielded) @resume(rt, .{});
    const got: u32 = rt.state.done;
    // p is a *u8 over a u32: the deref yields the low byte of 0x1234 (0x34 = 52) on this target,
    // and what this case pins is the deref's type (a first-order slot read, not a value deref).
    if (got != 0x34) {
        std.debug.print("FAIL const-deref-binding: got {d} want {d}\n", .{ got, 0x34 });
        return error.SnapshotViolation;
    }
    std.debug.print("ok: {d}\n", .{got});
}

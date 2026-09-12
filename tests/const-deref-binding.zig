// A pointer deref bound to a const inside a z_fn across a suspend (`const v = p.*` with p from
// @ptrCast). The chain descent must tell a first-order load (slot read) apart from a second-order
// load (deref of a value): the V75 fix made the const-binding path descend one childType level
// instead of taking the root slot type as the value's type (the old symptom was "expected '*u8',
// found 'u8'", plain-fn semantics were already correct). The direct-deref spelling is covered by
// tests/ptrcast-cross.zig. Promoted from the G2 inbox: the marker was missing, so spec 1.1's
// must-contain rule masked the capability this case is about.
const std = @import("std");
pub const ztask_meta = struct {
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
    std.debug.print("ok: {d}\n", .{rt.state.done});
}

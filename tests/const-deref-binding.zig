// [V75] Pointer deref value bound to a const (`const v = p.*`, where p comes from @ptrCast).
// Mechanism: the chain descent distinguishes "first-order load (slot read)" from "second-order load
// (deref of a value)" --
// a deref records a step (the type descends one childType level); otherwise the root slot type *u8
// is taken as the v type
// (a false reject "expected '*u8', found 'u8'"; the same code in a plain fn is fine).
// [tests-bug] Inside a z_fn, `const v = <pointer produced by @ptrCast/@volatileCast>.*`
// -> a compile-time type-mismatch reject (expected type '*u8', found 'u8'), not specific to
// crossing segments.
// Symptom: the same code compiles and runs fine in a plain fn (52); inside a z_fn it errors even
// with no @yield
//       (experiments t5/t7 vs t8 on 2026-08-28 are the decisive comparison) -- unrelated to
//       snapshots or segments,
//       it is a misjudgement of cross-type pointer deref by the z_fn const-binding path
//       (validate_const collection and type inference):
//       it expects '*u8' but sees 'u8', apparently pre-registering the const binding target as the
//       pointer slot type (which shows
//       when the child type differs from the slot decl type).
// Workaround: `@yield(); return p.*;` (a direct deref, no const binding) works
//       (tests/ptrcast-cross.zig is that shape).
// Expected end state: `const v = p.*` compiles normally inside a z_fn (the same semantics as a plain fn).
// Next step: trace the konst binding's type inference chain (a z_fn-specific transform) and compare
// the frame slot
//        child type against the decl type difference branch.
const std = @import("std");
pub const ztask_meta = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
z_fn job() u32 {
    var x: u32 = 0x1234;
    const p: *u8 = @as(*u8, @ptrCast(&x));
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

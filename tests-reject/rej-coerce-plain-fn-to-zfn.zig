// error: cannot convert 'fn (u32) u32' to z_fn
// The z_fn bit is not a coercion source or target: a plain function cannot be assigned to a
// value whose type is an actor's fn type, and the reverse (z_fn to a fn pointer) is pinned by
// rej-zfn-as-fnptr.zig. Both branches live in the same coercion site (Sema.zig:29267-29273).
const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

z_fn helper(v: u32) u32 {
    _ = @yield();
    return v;
}
fn plain(v: u32) u32 {
    return v;
}
pub fn main() void {
    const f: @TypeOf(helper) = plain;
    _ = f;
}

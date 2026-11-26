// error: cannot convert 'fn (u32) u32' to zfn
// The zfn bit is not a coercion source or target: an ordinary function cannot be assigned to a
// value whose type is a zfn's fn type, and the reverse (zfn to a fn pointer) is pinned by
// rej-zfn-as-fnptr.zig. Both branches live in the same coercion site (Sema.zig:29267-29273).
const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

zfn helper(v: u32) u32 {
    _ = @yield();
    return v;
}
fn ordinary_fn(v: u32) u32 {
    return v;
}
pub fn main() void {
    const f: @TypeOf(helper) = ordinary_fn;
    _ = f;
}

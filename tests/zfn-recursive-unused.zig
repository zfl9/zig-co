const std = @import("std");

// Two z_fns that zcall each other in a cycle but are referenced by nothing. No code path
// needs their frames, so Sema never analyzes their bodies, records no zcall edges and the
// recursion diagnostic stays quiet. This pins the boundary of that diagnostic: it fires for a
// cycle whose frames would be synthesized, not for every cycle written down. The analyzed
// shapes are the rejects (tests-reject/rej-zfn-recursive.zig and its indirect sibling).
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

zfn dead_a(n: u32) u32 {
    if (n == 0) return 0;
    return zcall dead_b(n - 1);
}

zfn dead_b(n: u32) u32 {
    if (n == 0) return 1;
    return zcall dead_a(n - 1);
}

pub fn main() !void {
    const n = 41 + 1;
    if (n != 42) return error.BadValue;
    std.debug.print("ok zfn-recursive-unused: {d}\n", .{n});
}

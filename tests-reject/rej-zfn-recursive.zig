// error: recursive z_fn is not supported
// A recursive z_fn (a z_call to itself): the synthesized frame embeds a union of every
// z_call target's frame, so a self-call makes the frame an infinitely sized recursive type.
// Sema records the z_call edges between z_fns and reports the cycle at the call that closes
// it; the pass would otherwise decline silently (its expansion re-entry guard, `z_expand_active`)
// and leave the generic marker backstop at codegen. See docs/zpass-open-issues.md item 20 for
// the indirect form (`rej-zfn-recursive-indirect.zig` cycles a -> b -> c -> a) and for why an
// unused cycle is not rejected (bodies that no code path needs are never analyzed, so they
// record no edges -- verified by probe).
// The body deliberately uses z_call without @yield: with both, the spec 1.1 mix guard
// ("z_fn cannot mix z_call and @yield") would fire first and hide the recursion path.
const std = @import("std");

pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};

z_fn fact(n: u32, acc: u32) u32 {
    if (n == 0) return acc;
    if (n == 1) return acc;
    const r = z_call fact(n - 1, acc * n);
    return r;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, fact, .{4, 1});
    _ = rt;
}
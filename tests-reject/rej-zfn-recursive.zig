// error: recursive zfn is not supported
// note: a zcall child frame is inlined into its caller's frame, so a cycle would need an infinite frame type
// A recursive zfn (a zcall to itself): the synthesized frame embeds a union of every
// zcall target's frame, so a self-call makes the frame an infinitely sized recursive type.
// Sema records the zcall edges between z_fns and reports the cycle at the call that closes
// it; the pass cannot lower it either (the child frame is embedded in the caller's, so a cycle
// never publishes one) and is refused at the call site's frame lookup, which leaves the front-end
// diagnostic as the only one the user sees. See
// tests-reject/rej-zfn-recursive-indirect.zig for the indirect form (it cycles a -> b -> c -> a)
// and for why an
// unused cycle is not rejected (bodies that no code path needs are never analyzed, so they
// record no edges -- verified by probe).
// The body deliberately uses zcall without @yield: with both, the mix guard
// ("zfn cannot mix zcall/zfor and @yield") would fire first and hide the recursion path.
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

zfn fact(n: u32, acc: u32) u32 {
    if (n == 0) return acc;
    if (n == 1) return acc;
    const r = zcall fact(n - 1, acc * n);
    return r;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, fact, .{ 4, 1 });
    _ = rt;
}

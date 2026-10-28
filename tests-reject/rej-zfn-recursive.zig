// error: recursive z_fn is not supported
// A recursive z_fn (a z_call to itself): the synthesized frame embeds a union of every
// z_call target's frame, so a self-call makes the frame an infinitely sized recursive type.
// Sema records the z_call edges between z_fns and reports the cycle at the call that closes
// it; the pass cannot lower it either (the child frame is embedded in the caller's, so a cycle
// never publishes one) and declines at the call site's frame lookup, which leaves the front-end
// diagnostic as the only one the user sees. See
// tests-reject/rej-zfn-recursive-indirect.zig for the indirect form (it cycles a -> b -> c -> a)
// and for why an
// unused cycle is not rejected (bodies that no code path needs are never analyzed, so they
// record no edges -- verified by probe).
// The body deliberately uses z_call without @yield: with both, the mix guard
// ("z_fn cannot mix z_call and @yield") would fire first and hide the recursion path.
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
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
    const rt = try @spawn(alloc, fact, .{ 4, 1 });
    _ = rt;
}

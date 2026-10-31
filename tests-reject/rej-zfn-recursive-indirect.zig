// error: recursive zfn is not supported
// note: a zcall child frame is inlined into its caller's frame, so a cycle would need an infinite frame type
// Indirect recursion: a -> b -> c -> a. The synthesized frame embeds the frames of every
// zcall target, so any cycle -- not just a direct self-call -- is an infinitely sized
// recursive type. Sema records the zcall edges between z_fns and reports the cycle at the
// call that closes it (the Sema-side graph is the only place that still knows the call
// site; the pass meets the same shape through its expansion re-entry guard, where it can
// only decline silently and leave the generic pseudo-instruction backstop at codegen).
// The bodies deliberately use zcall without @yield: with both, the mix guard
// ("zfn cannot mix zcall and @yield") would fire first and hide the recursion path.
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

zfn cycle_a(n: u32) u32 {
    if (n == 0) return 0;
    return zcall cycle_b(n - 1);
}

zfn cycle_b(n: u32) u32 {
    if (n == 0) return 1;
    return zcall cycle_c(n - 1);
}

zfn cycle_c(n: u32) u32 {
    if (n == 0) return 2;
    return zcall cycle_a(n - 1);
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, cycle_a, .{3});
    _ = rt;
}

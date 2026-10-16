// error: recursive z_fn is not supported
// Indirect recursion: a -> b -> c -> a. The synthesized frame embeds the frames of every
// z_call target, so any cycle -- not just a direct self-call -- is an infinitely sized
// recursive type. Sema records the z_call edges between z_fns and reports the cycle at the
// call that closes it (the Sema-side graph is the only place that still knows the call
// site; the pass meets the same shape through its expansion re-entry guard, where it can
// only decline silently and leave the generic pseudo-instruction backstop at codegen).
// The bodies deliberately use z_call without @yield: with both, the spec 1.1 mix guard
// ("z_fn cannot mix z_call and @yield") would fire first and hide the recursion path.
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

z_fn cycle_a(n: u32) u32 {
    if (n == 0) return 0;
    return z_call cycle_b(n - 1);
}

z_fn cycle_b(n: u32) u32 {
    if (n == 0) return 1;
    return z_call cycle_c(n - 1);
}

z_fn cycle_c(n: u32) u32 {
    if (n == 0) return 2;
    return z_call cycle_a(n - 1);
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, cycle_a, .{3});
    _ = rt;
}

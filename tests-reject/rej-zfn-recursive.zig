// error: TODO (LLVM): z_call marker reached codegen (z_lower NYI)
// A recursive z_fn (a z_call to itself): the synthesized frame embeds a union of every
// z_call target's frame, so a self-call makes the frame an infinitely sized recursive type.
// The compositor currently declines the shape through its re-entry cycle guard (z_lower
// `z_expand_active`: "recursive z_call re-entry means skip (infinite frames illegal anyway,
// the outer layer rejects harder)"), so the marker survives to codegen and the pass backstop
// reports its generic NYI message. The rejection is graceful (never a crash) -- that is what
// this case pins; a dedicated "recursive z_fn" diagnostic naming the cycle is the known
// improvement target (booked as item 20 in docs/zpass-open-issues.md; candidate site: Sema's
// z_call analysis detecting a direct self-call).
// The body deliberately uses z_call without @yield: with both, the spec 1.1 mix guard
// ("z_fn cannot mix z_call and @yield") would fire first and hide the recursion path.
const std = @import("std");

pub const ztask_meta = struct {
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
// error: recursive zfn is not supported
// note: a zcall child frame is inlined into its caller's frame, so a cycle would need an infinite frame type
// A purely tail recursive cycle: both sites are `return zcall ...`, so site inlining would
// replace each site and remove the child frames. The Sema edge check runs before that decision,
// and the nested edge is recorded under the callee's func index while the outer callee is being
// inlined, so the cycle still closes. The dialect rejects recursion unconditionally
// (z-spec.md §11.1); this case pins that the inline cannot bypass the check when the edge is found
// inside an inline body. The note's frame-size wording is the general rationale; here the
// rejection is the language rule, not an infinite frame type.
const std = @import("std");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn inline_a(n: u32) u32 {
    if (n == 0) return 0;
    return zcall inline_b(n - 1);
}

zfn inline_b(n: u32) u32 {
    if (n == 0) return 1;
    return zcall inline_a(n - 1);
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, inline_a, .{3});
    _ = rt;
}

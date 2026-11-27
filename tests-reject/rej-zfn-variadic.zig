// error: zfn cannot be variadic
// Variadic parameters are a C-ABI feature and cannot coexist with the hidden zfn parameter
// tail that Sema and the pass interpret positionally.
const std = @import("std");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn leaf(v: u32, ...) u32 {
    @yield();
    return v;
}
pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa_state.allocator();
    const t = try @spawn(a, leaf, .{@as(u32, 41)});
    while (t.state == .yielded) @resume(t, {});
}

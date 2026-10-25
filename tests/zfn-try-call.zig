// Combined: try unwrapping an error-union z_call result plus a cross-suspend use (an idiomatic Zig
// construct).
// The unwrapped try payload crosses multiple segments (two @yields) -- a supported path (measured passing).
// Note: combining two try-unwrapped results across segments is a known boundary (a residual
// Liveness crash; see progress).
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = anyerror!u32;
    pub const ResumeArg = struct {};
};

z_fn maybe(id: u32) anyerror!u32 {
    _ = @yield();
    if (id > 10) return error.TooBig;
    return id * 2;
}

// The spec's z-element classification forbids mixing z_call and @yield in one body: the bare
// suspension becomes a call into this leaf, which suspends the same number of times (z_call
// only connects; the leaf owns the parking).
z_fn yield_leaf() void {
    _ = @yield();
}
z_fn chef(n: u32) anyerror!u32 {
    const a = try z_call maybe(n);
    _ = z_call yield_leaf();
    _ = z_call yield_leaf();
    return a;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, chef, .{5});
    var n: u32 = 0;
    while (rt.state == .yielded) {
        @resume(rt, .{});
        n += 1;
        if (n > 8) return error.TooManyResumes;
    }
    // chef(5): a = maybe(5) = 10, used across two @yields
    if ((try rt.state.done) != 10) return error.Want10;
}

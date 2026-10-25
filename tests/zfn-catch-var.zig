// An explicit var binding of a catch-unwrapped result plus a cross-suspend use
// (it was once wrongly rejected: the block def_seq was recorded at the wrong time; now def_seq =
// the moment the result is born = supported)
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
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
z_fn chef(n: u32) u32 {
    var b: u32 = z_call maybe(n + 100) catch 7;
    b *= 1; // var needs one mutation (Zig semantics)
    _ = z_call yield_leaf();
    return b;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, chef, .{5});
    var n: u32 = 0;
    while (rt.state == .yielded) {
        @resume(rt, .{});
        n += 1;
        if (n > 5) return error.TooManyResumes;
    }
    // maybe(105) errors -> catch 7
    if (rt.state.done != 7) return error.Want7;
}

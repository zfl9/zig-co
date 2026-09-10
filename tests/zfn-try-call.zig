// Combined: try unwrapping an error-union z_call result plus a cross-suspend use (an idiomatic Zig
// construct).
// The unwrapped try payload crosses multiple segments (two @yields) -- a supported path (measured passing).
// Note: combining two try-unwrapped results across segments is a known boundary (a residual
// Liveness crash; see progress).
const std = @import("std");

z_fn maybe(id: u32) anyerror!u32 {
    @yield();
    if (id > 10) return error.TooBig;
    return id * 2;
}

z_fn chef(n: u32) anyerror!u32 {
    const a = try z_call maybe(n);
    @yield();
    @yield();
    return a;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, chef, .{5});
    var sig: u8 = undefined;
    var n: u32 = 0;
    while (true) {
        sig = @resume(rt);
        n += 1;
        if (n > 8) std.debug.panic("too many resumes", .{});
        if (sig == 1) break;
    }
    // chef(5): a = maybe(5) = 10, used across two @yields
    if ((try rt.result) != 10) std.debug.panic("zfn-try-call: want 10, got {d}", .{try rt.result});
}
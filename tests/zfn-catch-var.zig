// Graduated (stable after the V59 B2 fix): an explicit var binding of a catch-unwrapped result plus
// a cross-suspend use
// (B2 once rejected it wrongly: the block def_seq was recorded at the wrong time; now def_seq = the
// moment the result is born = supported)
const std = @import("std");

z_fn maybe(id: u32) anyerror!u32 {
    @yield();
    if (id > 10) return error.TooBig;
    return id * 2;
}

z_fn chef(n: u32) u32 {
    var b: u32 = z_call maybe(n + 100) catch 7;
    b *= 1; // var needs one mutation (Zig semantics)
    @yield();
    return b;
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
        if (n > 5) std.debug.panic("zfn-catch-var: too many resumes", .{});
        if (sig == 1) break;
    }
    // maybe(105) errors -> catch 7
    if (rt.result != 7) std.debug.panic("zfn-catch-var: want 7, got {d}", .{rt.result});
}
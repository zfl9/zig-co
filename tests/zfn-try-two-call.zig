// Graduated (stable after the V59 B1 fix): two try-unwrapped results combined across segments --
// two try z_calls in the same segment, with return a+b crossing a suspend (B1 once had a residual
// Liveness crash, rc=134)
const std = @import("std");

z_fn maybe(id: u32) anyerror!u32 {
    @yield();
    if (id > 10) return error.TooBig;
    return id * 2;
}

z_fn worker() anyerror!u32 {
    const a = try z_call maybe(1);
    const b = try z_call maybe(2);
    @yield();
    return a + b;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    var sig: u8 = undefined;
    var n: u32 = 0;
    while (true) {
        sig = @resume(rt);
        n += 1;
        if (n > 8) std.debug.panic("zfn-try-two-call: too many resumes", .{});
        if (sig == 1) break;
    }
    // a=2, b=4 -> 6
    if ((try rt.result) != 6) std.debug.panic("zfn-try-two-call: want 6, got {d}", .{try rt.result});
}
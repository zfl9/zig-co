// Combined: error unions plus deep nesting (a z_call chain with the error propagating to the parent)
const std = @import("std");

z_fn leaf(n: u32) anyerror!u32 {
    @yield();
    if (n > 20) return error.TooDeep;
    return n + 1;
}

z_fn mid(n: u32) anyerror!u32 {
    const r = z_call leaf(n * 2);
    @yield();
    return r;
}

z_fn top(n: u32) anyerror!u32 {
    const r = z_call mid(n + 1);
    @yield();
    return r;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    // The success chain: top(0) -> mid(0+1=1) -> leaf(1*2=2) -> 2+1=3; after the return, each segment yields
    const rt = try @spawn(alloc, top, .{0});
    var sig: u8 = undefined;
    var n: u32 = 0;
    while (true) {
        sig = @resume(rt);
        n += 1;
        if (n > 10) @panic("too many resumes");
        if (sig == 1) break;
    }
    if (rt.result) |v| {
        if (v != 3) @panic("nested ok: want 3");
    } else |_| {
        @panic("nested ok: unexpected error");
    }
    // The error chain: top(30) -> mid(31*2=62) -> leaf(62>20) -> error.TooDeep propagates
    const rt2 = try @spawn(alloc, top, .{30});
    var sig2: u8 = undefined;
    var m: u32 = 0;
    while (true) {
        sig2 = @resume(rt2);
        m += 1;
        if (m > 10) @panic("too many resumes 2");
        if (sig2 == 1) break;
    }
    if (rt2.result) |_| {
        @panic("nested err: expected error");
    } else |e| {
        if (e != error.TooDeep) @panic("nested err: wrong error");
    }
}
// A z_fn error-union return value across a suspend (a common async IO scenario)
//   - returns anyerror!u32 (an explicit error set; frame synthesis at declaration time needs a
//   layoutable type)
//   - the success path returns id*2; the error path returns error.TooBig
//   - after @resume completes, main unwraps rt.result (the error union) with if/else
const std = @import("std");

z_fn half(id: u32) anyerror!u32 {
    @yield();
    if (id > 10) return error.TooBig;
    return id * 2;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, half, .{4});
    var sig: u8 = undefined;
    while (true) {
        sig = @resume(rt);
        if (sig == 1) break;
    }
    if (rt.result) |v| {
        if (v != 8) @panic("zfn-error-union: value mismatch");
    } else |_| {
        @panic("zfn-error-union: unexpected error");
    }
}
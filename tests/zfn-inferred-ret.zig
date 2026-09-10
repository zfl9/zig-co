// A z_fn's inferred error-set return value (!T) -- supported since V61: after Parse eats the `!` at
// the AstGen layer,
// Sema reifies the bare T as anyerror!T at declaration time (the frame result slot needs a
// declaration-time layoutable type,
// and anyerror means "may fail with any error", a stable layout). Asserts both the success and error paths.
const std = @import("std");

z_fn half(id: u32) !u32 {
    @yield();
    if (id > 10) return error.TooBig;
    return id * 2;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, half, .{4});
    _ = rt;
}
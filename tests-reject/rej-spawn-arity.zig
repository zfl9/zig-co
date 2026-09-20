// error: @spawn expects 3 or 4 arguments, found 2
// The fourth argument of `@spawn` is optional, so the builtin declares no fixed parameter count and
// the count is validated in AstGen's "@spawn" branch instead -- first thing in it, so the count is
// reported rather than something the missing argument would have caused further in.
const std = @import("std");

z_fn idle() u32 {
    _ = @yield();
    return 0;
}

pub fn main() !void {
    const gpa = std.heap.page_allocator;
    _ = @spawn(gpa, idle);
}

// error: function is a zfn; call it with 'zcall'
//
// A zfn body is never analyzed from a comptime frame: an ordinary call to a zfn is refused at the
// call site, and every primitive that enters a zfn body (`zcall`, `@spawn`, `@resume`, `@cancel`,
// `@yield`) refuses a comptime block before the callee is analyzed. That is what makes
// `singleValueRef`'s comptime arms an assertion about the runtime body path rather than a rejection
// a program can reach: `lowerFnBody` runs from `PerThread.analyzeFnBodyInner`, which produces the
// runtime AIR, and no comptime evaluation goes through it.
const std = @import("std");
zfn leaf() void {
    @yield();
}
zfn comp() void {
    _ = @yield();
    comptime {
        leaf();
    }
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const t = try @spawn(gpa.allocator(), comp, .{});
    _ = t;
}

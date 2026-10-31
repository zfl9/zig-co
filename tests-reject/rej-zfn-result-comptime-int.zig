// error: zfn result type must not be comptime-only, found 'comptime_int'
// note: a zfn is a runtime coroutine: a comptime-only result would force the whole body into comptime
// The second comptime-only result shape: a comptime-known integer has no machine representation
// either, so the same registration gate refuses it. Companion to rej-zfn-result-comptime-only.zig.
const std = @import("std");
zfn f() comptime_int {
    _ = @yield();
    return 1;
}
zfn comp() void {
    _ = zcall f();
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const t = try @spawn(gpa.allocator(), comp, .{});
    _ = t;
}

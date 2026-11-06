// error: zfn return type must not be comptime-only, found 'type'
// note: a zfn is a runtime coroutine: a comptime-only result would force the whole body into comptime
// A zfn's result is the value a caller reads back across a suspension, so it has to exist at
// runtime. `type` is comptime-only: accepting it as a result would put the whole body in comptime,
// the same rule that rejects the z primitives inside a comptime block. Refused where the result type
// is registered, so the pass never sees a body whose result slot cannot exist.
const std = @import("std");
zfn f() type {
    _ = @yield();
    return u32;
}
zfn comp() void {
    _ = zcall f();
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const t = try @spawn(gpa.allocator(), comp, .{});
    _ = t;
}

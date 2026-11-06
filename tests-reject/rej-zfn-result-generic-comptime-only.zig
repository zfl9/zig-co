// error: zfn return type must not be comptime-only, found 'type'
// note: a zfn is a runtime coroutine: a comptime-only result would force the whole body into comptime
// The generic instantiation path into the same gate. A template's declared return type can be a
// comptime parameter, so the type only becomes concrete at the call; the instance's result is
// checked where the instantiation registers it, not only at the declaration.
const std = @import("std");
zfn gen(comptime T: type) T {
    _ = @yield();
    return undefined;
}
zfn comp() void {
    _ = zcall gen(type);
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const t = try @spawn(gpa.allocator(), comp, .{});
    _ = t;
}

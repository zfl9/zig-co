const std = @import("std");
// P4b: z_call 泛型 comptime T 与 @spawn 同权
z_fn genericAdd(comptime T: type, a: T, b: T) T {
    return a + b;
}
z_fn worker() u32 {
    const v = z_call genericAdd(u32, 3, 4);
    @yield();
    return v;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), worker, .{});
    while (@resume(rt) == 0) {}
    if (rt.result != 7) @panic("zcall generic comptime fail");
}

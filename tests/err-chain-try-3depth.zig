const std = @import("std");
// Error union try chain across three z_call levels plus suspends
const E = error{ Bad, Oom };

z_fn leaf(v: u32) E!u32 {
    @yield();
    if (v == 0) return error.Bad;
    return v * 2;
}
z_fn mid(v: u32) E!u32 {
    const x = try z_call leaf(v);
    @yield();
    return x + 1;
}
z_fn top(v: u32) E!u32 {
    const x = try z_call mid(v);
    return x + 1;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa.allocator();
    const r1 = try @spawn(a, top, .{@as(u32, 5)});
    while (@resume(r1) != 1) {}
    if ((r1.result catch 0) != 12) @panic("want 12");
    const r2 = try @spawn(a, top, .{@as(u32, 0)});
    while (@resume(r2) != 1) {}
    if (r2.result != error.Bad) @panic("want Bad");
}

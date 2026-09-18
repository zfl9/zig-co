// Nested cancel propagation: an outer cancel rewinds the inner, which rewinds the outer.
// outer: z_call inner(1) -> z_call leafB(100); inner: z_call leafA() -> ret 7.
// first drive yields (g=1), then @cancel; the cancel drive wakes leafA at its resume point and it
// returns naturally -> the done join sees
// canceling -> inner rewinds (ret 7 never runs, the following leafB never runs); end state canceled, g==11.
const std = @import("std");
pub const ztask_traits = struct { pub const ResultType = u32; pub const ResumeArg = struct {}; };
var g: u32 = 0;

z_fn leafA() void {
    g = g + 1;
    _ = @yield();
    g = g + 10;
}
z_fn leafB(v: u32) void {
    g = g + v;
    _ = @yield();
    g = g + 1000;
}
z_fn inner(v: u32) u32 {
    _ = v;
    z_call leafA(); // g: 1 -> 11 (done then rewind after the cancel drive)
    return 7; // never runs
}
z_fn outer(v: u32) u32 {
    const r = z_call inner(v); // rewind point
    z_call leafB(100); // never runs
    return r + 999; // never runs
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    g = 0;
    const t = try @spawn(alloc, outer, .{@as(u32, 1)});
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded,
    }
    if (g != 1) return error.BadG;
    // 09-05 semantics: @cancel = set the flag plus drive; one drive is terminal (canceled) and no
    // further @resume is allowed
    // (a re-drive after the end state hits the drive guard panic; proven when P3-1 F took over on
    // the evening of 2026-09-07, section 7.34).
    @cancel(t, .{});
    switch (t.state) {
        .canceled => {},
        else => return error.NotCanceled,
    }
    if (g != 11) return error.BadFinal;
}

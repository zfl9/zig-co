// Nested cancel propagation: an outer cancel rewinds the inner, which rewinds the outer.
// outer: zcall inner(1) -> zcall leafB(100); inner: zcall leafA() -> ret 7.
// first drive yields (g=1), then @cancel; the cancel drive wakes leafA at its resume point and it
// returns naturally -> the done join sees
// canceling -> inner rewinds (ret 7 never runs, the following leafB never runs); end state canceled, g==11.
const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
var g: u32 = 0;

zfn leafA() void {
    g = g + 1;
    _ = @yield();
    g = g + 10;
}
zfn leafB(v: u32) void {
    g = g + v;
    _ = @yield();
    g = g + 1000;
}
zfn inner(v: u32) u32 {
    _ = v;
    zcall leafA(); // g: 1 -> 11 (done then rewind after the cancel drive)
    return 7; // never runs
}
zfn outer(v: u32) u32 {
    const r = zcall inner(v); // rewind point
    zcall leafB(100); // never runs
    return r + 999; // never runs
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    g = 0;
    const t = try @spawn(alloc, outer, .{@as(u32, 1)});
    defer settle_and_free(t, alloc);
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded,
    }
    if (g != 1) return error.BadG;
    // 09-05 semantics: @cancel = set the flag plus drive; one drive is terminal (canceled) and no
    // further @resume is allowed
    // (a re-drive after the end state hits the drive guard panic).
    @cancel(t, .{});
    switch (t.state) {
        .canceled => {},
        else => return error.NotCanceled,
    }
    if (g != 11) return error.BadFinal;
}

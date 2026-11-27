// Slice 3: a zcall argument references a cross-segment def (seg0 def -> zcall(1) arg) -> frame spill slot.
// a=g+5 is defined before zcall(0) (a=5); leafA first drive g=1, tail 11;
// zcall leafB(a): first drive g=11+5=16, tail 1016; return g+5=1021.
// Expect: link succeeds, RUN=0 (done payload == 1021).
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
zfn comp() u32 {
    const a = g + 5; // seg0 def a=5 (survives across zcall(0))
    zcall leafA(); // g: 1 -> 11
    zcall leafB(a); // g: 16 -> 1016 (argument spilled across segments)
    return g + 5; // 1021
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    g = 0;
    const t = try @spawn(gpa.allocator(), comp, .{});
    defer settle_and_free(t, gpa.allocator());
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded1,
    }
    if (g != 1) return error.WrongSeg1;
    @resume(t, .{});
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded2,
    }
    if (g != 16) return error.WrongSeg2;
    @resume(t, .{});
    switch (t.state) {
        .done => |v| {
            if (v != 1021) return error.BadRes;
        },
        else => return error.NotDone,
    }
}

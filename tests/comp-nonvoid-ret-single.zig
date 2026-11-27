// comp non-void R: comp returns u32 (with a void zcall callee zfn). The spawn first drive yields ->
// after resume done carries payload == g+41. Verifies result-pointer pre-synthesis plus a store at
// each chain tail.
// Expect: link succeeds, RUN=0.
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

zfn comp() u32 {
    zcall leafA();
    return g + 41;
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
        .done => |v| {
            if (v != 52) return error.BadRes; // 1+10+41
        },
        else => return error.NotDone,
    }
}

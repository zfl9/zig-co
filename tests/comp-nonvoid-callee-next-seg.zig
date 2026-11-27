// A non-void R zcall callee zfn (result used in the immediately following segment): comp calls
// leafR() u32; the zres slot
// stores the result and loads it after done for the tail segment's v+100. Verifies the zres slot
// plus the z instruction->load remap.
// Expect: link succeeds, RUN=0; done payload == 111.
const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

var g: u32 = 0;

zfn leafR() u32 {
    g = g + 1;
    _ = @yield();
    g = g + 10;
    return g; // a non-void R leaf is already supported
}

zfn comp() u32 {
    // non-void callee zfn: the result is used in the immediately following segment (the tail)
    const v = zcall leafR();
    return v + 100;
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
        .done => |x| {
            if (x != 111) return error.BadRes; // (1+10)+100
        },
        else => return error.NotDone,
    }
}

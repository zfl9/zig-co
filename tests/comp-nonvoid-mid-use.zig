// A non-void R zcall result used in mid plus a second zcall plus comp's own non-void R: the zres slot
// is logically a union (leafA u32 result -> mid g=a*2) -> read before leafB's first drive overwrites it.
// Numeric: g=1 -> leafA tail 11 -> a=11, g=22 -> leafB head 122 yield -> tail 1122 done.
// Expect: link succeeds, RUN=0; done payload == 1122.
const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

var g: u32 = 0;

zfn leafA() u32 {
    g = g + 1;
    _ = @yield();
    g = g + 10;
    return g;
}

zfn leafB() void {
    g = g + 100;
    _ = @yield();
    g = g + 1000;
}

zfn comp() u32 {
    const a = zcall leafA(); // non-void
    g = a * 2; // use in the segment right after mid(0)
    zcall leafB(); // second zcall (void)
    return g; // tail segment (R non-void: a tail store)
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
    // leafA tail 11 -> a=11 -> g=22 -> leafB head 122
    if (g != 122) return error.WrongSeg2;
    @resume(t, .{});
    switch (t.state) {
        .done => |v| {
            // leafB tail 1122 -> return g=1122
            if (v != 1122) return error.BadRes;
        },
        else => return error.NotDone,
    }
}

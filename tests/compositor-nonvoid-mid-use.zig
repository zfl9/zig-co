// A non-void zcall result used in the mid segment, followed by a second zcall and the
// compositor's own non-void return: the result slot is read before the second call overwrites it.
// Expect 1122.
const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

var g: u32 = 0;

zfn leafA() u32 {
    g = g + 1;
    @yield();
    g = g + 10;
    return g;
}

zfn leafB() void {
    g = g + 100;
    @yield();
    g = g + 1000;
}

zfn compositor() u32 {
    const a = zcall leafA(); // non-void
    g = a * 2; // use in the segment right after mid(0)
    zcall leafB(); // second zcall (void)
    return g; // tail segment (R non-void: a tail store)
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    g = 0;
    const t = try @spawn(heap.allocator(), compositor, .{});
    defer settle_and_free(t, heap.allocator());
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded1,
    }
    if (g != 1) return error.WrongSeg1;
    @resume(t, {});
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded2,
    }
    // leafA tail 11 -> a=11 -> g=22 -> leafB head 122
    if (g != 122) return error.WrongSeg2;
    @resume(t, {});
    switch (t.state) {
        .done => |v| {
            // leafB tail 1122 -> return g=1122
            if (v != 1122) return error.BadRes;
        },
        else => return error.NotDone,
    }
}

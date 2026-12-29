// A zcall argument references a value defined before the first zcall. On a resumed drive that
// zcall is re-entered without re-running the pre-call segment, so the argument travels through
// the child frame's parameter slot. Expect g = 301.
const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const ResumeArg = void;
};

var g: u32 = 0;

zfn leafC(v: u32) void {
    g = g + v;
    @yield();
    g = g + 100;
}

zfn compositor() void {
    const p = g + 1; // before-first-call def
    zcall leafC(p); // the argument points at before-first-call
    g = g + 1; // tail
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    g = 100;
    const t = try @spawn(heap.allocator(), compositor, .{});
    defer settle_and_free(t, heap.allocator());
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded1,
    }
    if (g != 201) return error.WrongSeg1; // 100+101
    @resume(t, {});
    switch (t.state) {
        .done => {},
        else => return error.NotDone,
    }
    if (g != 302) return error.WrongSeg2; // 201+100=301 -> tail +1 = 302
}

// The local's storage is initialized by a zcall result after the suspend, then its address escapes:
// once through the zfn return value and once through an ordinary call argument. Both holders can
// read the address in a later segment, so the local stays in the frame for both shapes.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

const P = struct { x: u32 };

pub const ZContext = struct {
    pub const Result = *P;
    pub const ResumeArg = void;
};

zfn leaf() P {
    @yield();
    return .{ .x = 13 };
}

fn keep(p: *P) *P {
    return p;
}

zfn return_address() *P {
    var x: P = zcall leaf();
    return &x;
}

zfn call_escape() *P {
    var x: P = zcall leaf();
    return keep(&x);
}

fn run(comptime f: anytype, alloc: std.mem.Allocator) !void {
    const task = try @spawn(alloc, f, .{});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, {});
    const got = switch (task.state) {
        .done => |value| value,
        else => @panic("task did not finish"),
    };
    if (got.x != 13) @panic("escaped initialized local");
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    try run(return_address, alloc);
    try run(call_escape, alloc);
}

// A zero-sized zcall result stored through a volatile pointer. Expect: 1.
// A zero-sized result takes the zero-width value path; the source volatile store remains caller
// tail code and needs no result slot.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

const Empty = struct {};

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

fn take(_: Empty) u32 {
    return 1;
}

zfn callee() Empty {
    @yield();
    return .{};
}

zfn caller() u32 {
    var value: Empty = .{};
    const p: *volatile Empty = @ptrCast(&value);
    p.* = zcall callee();
    return take(value);
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const a = heap.allocator();
    const t = try @spawn(a, caller, .{});
    defer t.free(a);
    while (t.state == .yielded) @resume(t, {});
    switch (t.state) {
        .done => |v| if (v != 1) return error.BadResult,
        else => return error.NotDone,
    }
}

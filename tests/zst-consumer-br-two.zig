// A zero-sized zcall result delivered to two block branches. Expect: 2.
// This is a multi-use shape whose uses are brs, not ordinary call arguments.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

const Empty = struct {};

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

fn take(_: Empty) u32 {
    return 1;
}

zfn callee() Empty {
    _ = @yield();
    return .{};
}

zfn caller(flag: bool) u32 {
    const e = zcall callee();
    const b = if (flag) blk: {
        break :blk e;
    } else blk: {
        break :blk e;
    };
    return take(b) + take(b);
}

pub fn main() !void {
    var gpa_state: Heap = .{};
    defer gpa_state.deinit();
    const a = gpa_state.allocator();
    const t = try @spawn(a, caller, .{true});
    defer t.free(a);
    while (t.state == .yielded) @resume(t, .{});
    switch (t.state) {
        .done => |v| if (v != 2) return error.BadResult,
        else => return error.NotDone,
    }
}

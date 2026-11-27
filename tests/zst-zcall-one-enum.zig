// A one-variant enum returned by a zcall callee and consumed by an ordinary call and by the two
// reflection readers. Expect: 1. The tag has no bits; the result still has to reach its consumers
// after the callee's drive, and `@intFromEnum`/`@tagName` must name the one tag without lowering a
// `u0` integer.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

const One = enum { only };

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

fn take(_: One) u32 {
    return 1;
}

zfn callee() One {
    _ = @yield();
    return .only;
}

zfn caller() u32 {
    const e = zcall callee();
    if (@intFromEnum(e) != 0) return 0xdead;
    if (!std.mem.eql(u8, @tagName(e), "only")) return 0xdead;
    return take(e);
}

pub fn main() !void {
    var gpa_state: Heap = .{};
    defer gpa_state.deinit();
    const a = gpa_state.allocator();
    const t = try @spawn(a, caller, .{});
    defer t.free(a);
    while (t.state == .yielded) @resume(t, .{});
    switch (t.state) {
        .done => |v| if (v != 1) return error.BadResult,
        else => return error.NotDone,
    }
}

// A zero-sized zcall result with two consumers. Expect: 2. A result with no runtime bits takes no
// placement at all -- there is no frame slot for it -- so both ordinary-call uses must still see a
// defined value.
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

zfn caller() u32 {
    const e = zcall callee();
    return take(e) + take(e);
}

pub fn main() !void {
    var gpa_state: Heap = .{};
    defer gpa_state.deinit();
    const a = gpa_state.allocator();
    const t = try @spawn(a, caller, .{});
    defer t.free(a);
    while (t.state == .yielded) @resume(t, .{});
    switch (t.state) {
        .done => |v| if (v != 2) return error.BadResult,
        else => return error.NotDone,
    }
}

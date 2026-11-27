// A runtime parameter whose type is an empty error set over a ZST payload. Expect: 26. The payload
// has no bits, but the error code still occupies bytes; this is a non-zero-sized control around a
// ZST payload, not a zero-bit parameter.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

const E = error{};
const Empty = struct {};

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

zfn f(v: E!Empty) u32 {
    _ = @yield();
    if (v) |_| {} else |_| {}
    return 26;
}

pub fn main() !void {
    var gpa_state: Heap = .{};
    defer gpa_state.deinit();
    const a = gpa_state.allocator();
    const t = try @spawn(a, f, .{Empty{}});
    defer t.free(a);
    while (t.state == .yielded) @resume(t, .{});
    switch (t.state) {
        .done => |v| if (v != 26) return error.BadResult,
        else => return error.NotDone,
    }
}

// Zero-sized ResumeArg that is a one-variant enum, consumed by a switch after the yield. Expect:
// 23. The driver stores no payload bytes; the value is still the only tag.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

const One = enum { only };

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = One;
};

zfn worker() u32 {
    const e = @yield();
    return switch (e) {
        .only => 23,
    };
}

pub fn main() !void {
    var gpa_state: Heap = .{};
    defer gpa_state.deinit();
    const a = gpa_state.allocator();
    const t = try @spawn(a, worker, .{});
    defer t.free(a);
    while (t.state == .yielded) @resume(t, .only);
    switch (t.state) {
        .done => |v| if (v != 23) return error.BadResult,
        else => return error.NotDone,
    }
}

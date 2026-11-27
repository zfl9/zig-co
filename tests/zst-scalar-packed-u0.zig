// A packed struct whose only field is u0. Expect: 1.
// The type has no bytes, but its ABI representation is an integer with zero bits.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

const PackedZero = packed struct {
    z: u0 = 0,
};

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn worker() u32 {
    var p: PackedZero = .{};
    @yield();
    p.z = 0;
    return 1;
}

pub fn main() !void {
    var gpa_state: Heap = .{};
    defer gpa_state.deinit();
    const a = gpa_state.allocator();
    const t = try @spawn(a, worker, .{});
    defer t.free(a);
    while (t.state == .yielded) @resume(t, {});
    switch (t.state) {
        .done => |v| if (v != 1) return error.BadResult,
        else => return error.NotDone,
    }
}

// A runtime packed struct with a u0 field as the spawn Result. Expect: .done, zero-sized.
// The literal-return test (`zst-scalar-packed-u0-return`) covers the fold; this keeps the value in a
// runtime local across a suspension.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

const PackedZero = packed struct {
    z: u0 = 0,
};

pub const ZTaskContext = struct {
    pub const Result = PackedZero;
    pub const ResumeArg = struct {};
};

zfn worker(flag: bool) PackedZero {
    var p: PackedZero = .{};
    if (flag) p.z = 0;
    _ = @yield();
    return p;
}

pub fn main() !void {
    var gpa_state: Heap = .{};
    defer gpa_state.deinit();
    const a = gpa_state.allocator();
    const t = try @spawn(a, worker, .{true});
    defer t.free(a);
    while (t.state == .yielded) @resume(t, .{});
    switch (t.state) {
        .done => |v| {
            if (@sizeOf(@TypeOf(v)) != 0) return error.BadResult;
        },
        else => return error.NotDone,
    }
}

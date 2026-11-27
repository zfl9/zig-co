// A runtime packed struct with a u0 field as the spawn Result. Expect: .done, zero-sized.
// The literal-return test (`zst-scalar-packed-u0-return`) covers the fold; this keeps the value in a
// runtime local across a suspension.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

const PackedZero = packed struct {
    z: u0 = 0,
};

pub const ZContext = struct {
    pub const Result = PackedZero;
    pub const ResumeArg = void;
};

zfn worker(flag: bool) PackedZero {
    var p: PackedZero = .{};
    if (flag) p.z = 0;
    @yield();
    return p;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const a = heap.allocator();
    const t = try @spawn(a, worker, .{true});
    defer t.free(a);
    while (t.state == .yielded) @resume(t, {});
    switch (t.state) {
        .done => |v| {
            if (@sizeOf(@TypeOf(v)) != 0) return error.BadResult;
        },
        else => return error.NotDone,
    }
}

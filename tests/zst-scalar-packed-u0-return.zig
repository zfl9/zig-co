// A packed struct with a u0 field as the spawn Result. Expect: .done, zero-sized.
// The packed representation is an integer with zero bits, unlike the normal struct control.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

const PackedZero = packed struct {
    z: u0 = 0,
};

pub const ZContext = struct {
    pub const Result = PackedZero;
    pub const ResumeArg = void;
};

zfn worker() PackedZero {
    @yield();
    return .{};
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const a = heap.allocator();
    const t = try @spawn(a, worker, .{});
    defer t.free(a);
    while (t.state == .yielded) @resume(t, {});
    switch (t.state) {
        .done => |v| {
            if (@sizeOf(@TypeOf(v)) != 0) return error.BadResult;
        },
        else => return error.NotDone,
    }
}

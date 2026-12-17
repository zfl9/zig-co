// A packed struct field destination (`*u4` with a packed bit offset) cannot use direct store
// delivery: the ABI result pointer is cast to a natural `*T`, which would write the low nibble
// instead of the packed field's read-modify-write. The site stays on the caller-side slot
// (`direct=0 stack=1`) and the ordinary packed-field store preserves the sibling nibble.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u8;
    pub const ResumeArg = void;
};

const Pair = packed struct { a: u4, b: u4 };

zfn idx(v: u4) u4 {
    @yield();
    return v;
}

zfn writer(init: u8) u8 {
    var s: Pair = @bitCast(init);
    s.b = zcall idx(5);
    return @bitCast(s);
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const t = try @spawn(alloc, writer, .{0x01});
    defer t.free(alloc);
    while (t.state == .yielded) @resume(t, {});
    switch (t.state) {
        .done => |value| if (value != 0x51) @panic("packed field delivery lost its bit offset"),
        else => @panic("expected done"),
    }
}

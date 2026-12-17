// A vector element destination carries a vector lane index, so the ABI result pointer's natural
// `*T` write cannot reproduce the element store's lowering. The site stays on the caller-side slot
// (`direct=0 stack=1`) and the ordinary element store writes the requested lane.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u16;
    pub const ResumeArg = void;
};

const Vec = @Vector(4, u4);

zfn idx(v: u4) u4 {
    @yield();
    return v;
}

zfn writer(init: u16) u16 {
    var vec: Vec = @bitCast(init);
    vec[2] = zcall idx(5);
    return @bitCast(vec);
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const expected: u16 = @bitCast(@as(Vec, .{ 0, 0, 5, 0 }));
    const t = try @spawn(alloc, writer, .{0});
    defer t.free(alloc);
    while (t.state == .yielded) @resume(t, {});
    switch (t.state) {
        .done => |value| if (value != expected) @panic("vector element delivery wrote the wrong lane"),
        else => @panic("expected done"),
    }
}

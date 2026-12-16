// Booked bug: a direct store delivery accepts a destination pointer whose AIR type carries a
// packed-field offset. `s.b` is a `*u4` pointer with `packed_offset.host_size == 1`,
// `bit_offset == 4`; the callee receives it through `*anyopaque`, casts it to a plain natural
// `*u4`, and writes the low nibble instead of doing the packed read-modify-write. Starting from
// `0x01` (`a = 1, b = 0`), `s.b = zcall idx(5)` must give `0x51`; observed result is `0x05`.
//
// Reproduce with the stage3 binary built at source stamp
// 30b3d8b472112dafb21f8c6af4fe4424b95b8411a9fcd3d7332a101456fcc943:
//   ./work/run-bug.sh bug-zcall-store-delivery-packed-field
// reports RUNFAIL (`error.BadResult`). The placement event is
// `call-result-placement: total=1 direct=1 stack=0 frame=0`; the callee's `ret` emits
// `store i4 ..., align 1` through the result pointer, writing the low nibble at byte offset 0.
//
// Repair route: reject destinations whose pointer type carries `packed_offset` or a vector
// element index in `storeAcceptsCalleeResult`, keeping the ordinary store (which honors the packed
// bit-field lowering). The same guard also rejects under-aligned destinations; see open-issues.md.
const std = @import("std");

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
    const alloc = std.heap.page_allocator;
    const t = try @spawn(alloc, writer, .{0x01});
    defer t.free(alloc);
    while (t.state == .yielded) @resume(t, {});
    switch (t.state) {
        .done => |v| if (v != 0x51) @panic("packed field delivery lost its bit offset"),
        else => @panic("expected done"),
    }
}

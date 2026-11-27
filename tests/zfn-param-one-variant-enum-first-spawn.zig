// A one-variant enum has a `u0` tag, so it is a single value; letting it into the frame would also
// put `u0` into the layout, which the LLVM lowerer cannot represent.
// Coverage: the enum never takes a slot, and the u32 behind it keeps slot 0 across the resume.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

const One = enum { only };

zfn headEnum(e: One, x: u32) u32 {
    @yield();
    _ = e;
    return x + 1;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const a = heap.allocator();
    const t = try @spawn(a, headEnum, .{ One.only, 10 });
    defer t.free(a);
    while (t.state == .yielded) @resume(t, {});
    if (t.state.done != 11) return error.Want11;
}

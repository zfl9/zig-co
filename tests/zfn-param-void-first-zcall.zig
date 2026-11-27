// A runtime `void` parameter through `zcall`: the child-call setup used to store the void value into
// the child frame, which is illegal AIR, and the reload loop would then load it back.
// Coverage: neither the setup stores nor the call's argument array may take a slot for it; the
// array still carries one entry per declared parameter, filled with the one value the type has.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn headVoid(v: void, x: u32) u32 {
    @yield();
    _ = v;
    return x + 1;
}

zfn caller() u32 {
    return zcall headVoid({}, 10);
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const a = heap.allocator();
    const t = try @spawn(a, caller, .{});
    defer t.free(a);
    while (t.state == .yielded) @resume(t, {});
    if (t.state.done != 11) return error.Want11;
}

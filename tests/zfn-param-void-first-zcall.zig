// A runtime `void` parameter through `zcall`: neither the setup stores nor the call's argument
// array takes a slot for it, while the array still carries one entry per declared parameter
// filled with the type's one value. Expect 11.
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

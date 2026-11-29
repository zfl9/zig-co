// A parameter read as a loop-switch head's operand, whose arm calls a `zcall` before jumping back to
// the head. The switch is the parameter's reader and repeats within one drive, so a preheader load
// would be laid in front of the head's initial store; the call's continuation is a drive entry that
// reaches the head while standing past that point, so the root proof refuses the hoist. The reader is
// the switch itself, so `user == container` skips the anchor proof: this is the one shape where only
// the root proof can refuse, and the prologue load (the only one that runs on every drive) is what
// the initial store reads.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn leaf(v: u32) u32 {
    if (v > 0) @yield();
    return v;
}

zfn worker(k: u32) u32 {
    var acc: u32 = 0;
    sw: switch (k) {
        5 => {
            acc +%= zcall leaf(1);
            continue :sw 6;
        },
        6 => {},
        else => {},
    }
    return acc;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const t = try @spawn(alloc, worker, .{5});
    defer t.free(alloc);
    while (t.state == .yielded) @resume(t, {});
    if (t.state.done != 1) return error.ValueMismatch;
}

// A parameter read in a loop-switch case whose arm calls a `zcall` before jumping back to the head:
// the call's continuation is a drive entry that reaches the head while standing past it, so a drive
// that resumes there skips the head's preheader load and would read the slot without the load having
// run. The root proof refuses the hoist on its own -- the anchor proof cannot, because the reader
// sits before the call -- and the prologue load is the only one that runs on every drive.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

const Phase = enum { first, second };

zfn leaf(v: u32) u32 {
    if (v > 0) @yield();
    return v;
}

zfn worker(k: u32) u32 {
    var acc: u32 = 0;
    sw: switch (@as(Phase, .first)) {
        .first => {
            acc +%= k;
            acc +%= zcall leaf(1);
            continue :sw .second;
        },
        .second => {},
    }
    return acc;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const t = try @spawn(alloc, worker, .{9});
    defer t.free(alloc);
    while (t.state == .yielded) @resume(t, {});
    if (t.state.done != 10) return error.ValueMismatch;
}

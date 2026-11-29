// A parameter read as a loop-switch head's operand, whose arm calls a `zcall` before jumping back to
// the head. The switch is the parameter's reader and repeats within one drive, so the preheader load
// is laid in front of the head's initial store. The call's continuation is a drive entry that stands
// past the container, but the head is exempt from the root proof: its parameter read is the initial
// store before the head label, and the dispatch jumps to that label without re-running the store. A
// drive resuming inside the arm never re-executes the head, so the preheader load runs on every path
// that reads the parameter and the placement is admissible.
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

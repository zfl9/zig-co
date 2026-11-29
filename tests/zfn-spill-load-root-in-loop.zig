// A spilled value read in a loop-switch case, with a `zcall` in the other case. The call's
// continuation reaches the switch head through the dispatch, so a drive resuming there reaches the
// reader without the switch preheader having run. The anchor proof passes (the reader's case path
// carries no suspension), so the root proof is the one that must refuse the hoist; the load stays at
// the reader, where every path that reads the value runs it.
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
    const v: u32 = k +% 7;
    var acc: u32 = 0;
    sw: switch (@as(u32, 0)) {
        0 => {
            acc +%= v;
            if (acc > 10) break :sw;
            continue :sw 1;
        },
        1 => {
            _ = zcall leaf(1);
            continue :sw 0;
        },
        else => {},
    }
    return acc;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const task = try @spawn(alloc, worker, .{0});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, {});
    // v = 7; case 0 reads it, case 1 yields, case 0 reads again (14) and breaks.
    if (task.state.done != 14) return error.ValueMismatch;
}

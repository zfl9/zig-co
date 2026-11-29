// A `zcall` result used directly as a loop-switch dispatch operand and read once more before that
// dispatch. Both reads stand in the segment the callee wrote, so the `.direct` gear places the
// result in the loop-switch slot; the reader grouping there is `unsharedGroups`, one load per
// reader, because no query rules out a re-entry rewriting the slot between the call and the reads.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn pick(x: u32) u32 {
    @yield();
    return x;
}

zfn machine() u32 {
    var acc: u32 = 0;
    sw: switch (@as(u32, 0)) {
        0 => {
            const r = zcall pick(5);
            acc +%= r;
            acc ^= r;
            continue :sw r;
        },
        5 => {},
        else => {},
    }
    return acc;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const t = try @spawn(alloc, machine, .{});
    defer t.free(alloc);
    while (t.state == .yielded) @resume(t, {});
    if (t.state.done != 0) return error.ValueMismatch;
}

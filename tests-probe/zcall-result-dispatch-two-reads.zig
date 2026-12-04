// A `zcall` result used directly as a loop-switch dispatch operand and read once more before that
// dispatch. Both reads stand in the segment the callee wrote, so the `.direct` gear places the
// result in the loop-switch slot and groups within the case body: one load at the earlier reader
// serves both (`body_first readers=2 loads=1`). The load cannot move in front of the loop because a
// re-entry rewrites the slot; a second suspension between the reads would split them.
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

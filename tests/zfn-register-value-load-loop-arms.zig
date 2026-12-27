// A spilled parameter-derived value read once in each arm of an `if` inside a loop body. Both
// arm groups are promoted to the same loop container preheader, so the same-anchor merge shares
// one preheader load (`register-value-load` reports `readers=2 loads=1 anchor_kind=cycle_container`).
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn worker(n: u32, g: u32, flag: bool) u32 {
    const v = g + 7;
    @yield();
    var acc: u32 = 0;
    var i: u32 = 0;
    while (i < n) : (i += 1) {
        if (flag) {
            acc +%= v +% i;
        } else {
            acc +%= v *% 2 +% i;
        }
    }
    return acc;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const t = try @spawn(alloc, worker, .{ 3, 5, true });
    defer t.free(alloc);
    while (t.state == .yielded) @resume(t, {});
    // v = 12; true branch adds v + i for i in 0..2.
    if (t.state.done != 39) return error.TrueValueMismatch;
    const u = try @spawn(alloc, worker, .{ 3, 5, false });
    defer u.free(alloc);
    while (u.state == .yielded) @resume(u, {});
    // false branch adds 2 * v + i for i in 0..2.
    if (u.state.done != 75) return error.FalseValueMismatch;
}

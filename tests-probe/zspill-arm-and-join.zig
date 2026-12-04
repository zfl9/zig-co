// A resume value read inside an `if` arm and again after the join: the reads stand in separate arms
// and neither arm's anchor reaches the other, so the refusal keeps two loads
// (`resume-value-load continuation readers=2 loads=2`). A parent reader before the branch would be a
// covering anchor; without one, hoisting either load would let a path read a load it never ran.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = u32;
};

zfn worker(flag: u32) u32 {
    const v: u32 = @yield();
    _ = @yield();
    var acc: u32 = 3;
    if (flag != 0) {
        acc += v;
    }
    acc += v;
    return acc;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    var flag: u32 = 0;
    while (flag <= 1) : (flag += 1) {
        const t = try @spawn(alloc, worker, .{flag});
        defer t.free(alloc);
        if (t.state != .yielded) return error.NotYielded;
        @resume(t, 7);
        if (t.state != .yielded) return error.NotYielded;
        @resume(t, 7);
        // flag = 0 -> 3 + 7 = 10; flag = 1 -> 3 + 7 + 7 = 17.
        const want: u32 = if (flag == 0) 10 else 17;
        if (t.state.done != want) return error.ValueMismatch;
    }
}

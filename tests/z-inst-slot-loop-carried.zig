// Nail: a z instruction's result slot delivered before a loop and read inside it, with the call site that
// closes the iteration standing after the read. The read shares the z instruction's own segment, so the
// linear criterion hands the slot the direct placement; the second iteration then reads whatever the
// driver wrote at the next resume instead of the value the first resume delivered. The yield case
// resumes with 1, 2, 3, so a stale read shows up in the sum (3 correct, 6 stale), and the call site
// case reads a callee result the same way while a second callee stands after the read. Disabling the
// loop-carried clause in `SlotLayout.zig`'s `Placement.zInstResultStaysInSegment` turns the yield case red, which is this
// file's reason to exist. Expected results: 1 + 1 + 1 = 3 and 3 * 10 + (0 + 2 + 4) = 36.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = u32;
};

zfn yield_bound_before_loop() u32 {
    const first = @yield();
    var acc: u32 = 0;
    var i: u32 = 0;
    while (i < 3) : (i += 1) {
        acc += first;
        _ = @yield();
    }
    return acc;
}

zfn callee(v: u32) u32 {
    _ = @yield();
    return v * 2;
}

zfn call_result_bound_before_loop(n: u32) u32 {
    const a = zcall callee(n);
    var acc: u32 = 0;
    var i: u32 = 0;
    while (i < 3) : (i += 1) {
        acc += a;
        const b = zcall callee(i);
        acc += b;
    }
    return acc;
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();

    const t = try @spawn(alloc, yield_bound_before_loop, .{});
    defer t.free(alloc);
    var next: u32 = 1;
    while (t.state == .yielded) {
        const arg = next;
        next += 1;
        @resume(t, arg);
    }
    if (t.state.done != 3) return error.YieldBoundWant3;

    const s = try @spawn(alloc, call_result_bound_before_loop, .{5});
    defer s.free(alloc);
    while (s.state == .yielded) @resume(s, 0);
    if (s.state.done != 36) return error.CallResultBoundWant36;
}

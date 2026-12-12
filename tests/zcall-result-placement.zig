// The three placements a call result can reach its consumer by, in one program. `direct_return`
// hands its result straight to its own return, which is the single delivery shape the emitter can
// pass through, so no slot is involved at all; `two_reads` reads the result twice inside the segment
// that produces it, so the slot it is delivered through does not have to survive a suspension;
// `crossing` reads its first result only after a second call site has run, which only the frame can
// carry, while that second result is read in its own segment; and the callees suspend three times
// before they return, which is the case the stack placement's lifetime argument has to get right (a
// callee takes the delivery pointer from the result argument of each call, so a resume hands it the
// slot this drive allocated).
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn multi_yield(v: u32) u32 {
    var i: u32 = 0;
    while (i < 3) : (i += 1) {
        @yield();
    }
    return v * 10;
}

zfn two_reads(v: u32) u32 {
    const r = zcall multi_yield(v);
    return r + r;
}

zfn direct_return(v: u32) u32 {
    // The identity coercion is folded by Sema, so the AIR site is still a direct return; at the
    // source level it keeps the site off the pure-tail merge path, which is what leaves the
    // `direct` placement with a site to report. `noinline` would keep the site too, but it also
    // forbids LLVM inlining; `@as` gives up only the Sema-level merge.
    return @as(u32, zcall multi_yield(v));
}

zfn crossing(v: u32) u32 {
    const r = zcall multi_yield(v);
    const t = zcall multi_yield(1);
    return r + t;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const same_segment = try @spawn(alloc, two_reads, .{3});
    defer same_segment.free(alloc);
    while (same_segment.state == .yielded) @resume(same_segment, {});
    if (same_segment.state.done != 60) return error.SameSegmentWant60;
    const passed = try @spawn(alloc, direct_return, .{3});
    defer passed.free(alloc);
    while (passed.state == .yielded) @resume(passed, {});
    if (passed.state.done != 30) return error.DirectWant30;
    const across = try @spawn(alloc, crossing, .{3});
    defer across.free(alloc);
    while (across.state == .yielded) @resume(across, {});
    if (across.state.done != 40) return error.CrossingWant40;
}

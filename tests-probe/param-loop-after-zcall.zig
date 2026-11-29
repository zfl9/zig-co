// A parameter and a call result read in the same loop that stands after a `zcall`: the call's
// continuation is a second drive entry, and it (like the entry body) stands before the loop's
// container. Both halves answer the preheader question with the same proof, so both name that
// container: `param-load-placement ... placement=preheader` and
// `call-result-load ... anchor_kind=container` report the same `container` and `anchor` id.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn child() u32 {
    @yield();
    return 7;
}

zfn worker(k: u32) u32 {
    const r = zcall child();
    var total: u32 = 0;
    var i: u32 = 0;
    while (i < 3) : (i += 1) {
        total +%= k;
        total ^= r;
    }
    return total;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const t = try @spawn(alloc, worker, .{5});
    defer t.free(alloc);
    while (t.state == .yielded) @resume(t, {});
    if (t.state.done != 2) return error.ValueMismatch;
}

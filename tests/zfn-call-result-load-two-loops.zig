// A stack call result read in two sequential loops. The result delivered by the callee must be the
// value both loops observe; the case pins the runtime result only, not the current preheader load
// count.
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

zfn worker(n: u32) u32 {
    const r = zcall child();
    var total: u32 = 0;
    var i: u32 = 0;
    while (i < n) : (i += 1) {
        total +%= r;
    }
    i = 0;
    while (i < n) : (i += 1) {
        total +%= r *% 2;
    }
    return total;
}

fn run(n: u32, want: u32) !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const t = try @spawn(alloc, worker, .{n});
    defer t.free(alloc);
    if (t.state != .yielded) @panic("worker did not park at the call");
    @resume(t, {});
    const got = switch (t.state) {
        .done => |value| value,
        else => @panic("worker did not finish"),
    };
    if (got != want) @panic("call-result loops disagree");
}

pub fn main() !void {
    try run(0, 0);
    try run(2, 42);
}

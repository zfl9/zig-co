// A `try` used as a zcall argument: the try instruction's own value is the payload read the pass
// substitutes for every use. The emitter reads the site's operands from the live inner `.call`
// when it lays the site down, so the child frame is filled from the payload read instead of an
// instruction the flat body never lays down.
// Expect: link succeeds, RUN=0; the caller returns (7 + 1) + 3 == 11.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

fn fallible() !u32 {
    return 7;
}

zfn leaf(v: u32) u32 {
    @yield();
    return v + 1;
}

zfn worker(n: u32) u32 {
    const r = zcall leaf(try fallible());
    return r + n;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const task = try @spawn(alloc, worker, .{@as(u32, 3)});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, {});
    if (task.state.done != 11) return error.Want11;
}

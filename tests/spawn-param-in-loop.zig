// A zfn parameter passed as a `@spawn` argument inside a loop. The child call is a cycle reader of
// the parameter, so its load goes in the loop's preheader; the expansion then appends the store of
// that argument into the child frame, and that store names the same `.arg`. The store is a reader
// too, because the user index is rebuilt after the expansion, so the parameter's load has to
// dominate it on every drive -- a store left naming the `.arg` would hand the child `undef` and the
// increment would land nowhere observable.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

zfn child(p: *u32) void {
    p.* += 1;
    @yield();
}

zfn parent(p: *u32) void {
    var i: u32 = 0;
    while (i < 2) : (i += 1) {
        if (@spawn(std.heap.page_allocator, child, .{p})) |t| {
            defer t.free(std.heap.page_allocator);
            @resume(t, {});
        } else |_| {}
    }
    @yield();
}

pub fn main() !void {
    var v: u32 = 0;
    const t = try @spawn(std.heap.page_allocator, parent, .{&v});
    while (t.state == .yielded) @resume(t, {});
    if (v != 2) return error.BadResult;
}

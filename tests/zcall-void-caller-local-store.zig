// A `void` zfn stores a non-void `zcall` result into a local: the call-result placement is
// `.store`, which resolves its own destination, and the caller has no function result location at
// all. Expect: 42.
//
// `Emitter.callResultLocation` picks the destination by the plan's `call_result_target`, and only
// the `.result` arm names `self.result_ptr`; `.container` and `.store` hand the callee storage they
// resolve themselves. A `void` body has no result location, so a lookup placed before the switch
// asked such a caller for a destination the site never used and aborted. The other store-delivery
// cases (`tests/zcall-store-delivery-*`) cannot reach this shape: each declares a non-void caller
// result, so the function result location exists there even when the target is not `.result`.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    pub const Result = void;
    pub const ResumeArg = struct {};
};

zfn leaf() u32 {
    _ = @yield();
    return 42;
}

zfn caller() void {
    var x: u32 = 0;
    x = zcall leaf();
    if (x != 42) @panic("BadStore");
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const task = try @spawn(alloc, caller, .{});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, .{});
    if (task.state != .done) return error.NotDone;
}

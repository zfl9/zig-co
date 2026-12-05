// Debug metadata corpus for hidden-name collisions. The user's ordinary `task`/`frame`/`result`
// locals keep their names because the hidden records are `z_*`; the extra `z_task` local and the
// `param_shadow` parameter force the whole hidden triplet to a `_` suffix. The runtime assertions
// pin the values, and `work/gates/check-zfn-debug-info.py` pins the names.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn shadowed(seed: u32) u32 {
    if (@task().canceling) return 0;
    var task: u32 = seed;
    var frame: u32 = seed + 1;
    var result: u32 = seed + 2;
    var z_task: u32 = seed + 3;
    @yield();
    task +%= 1;
    frame +%= 1;
    result +%= 1;
    z_task +%= 1;
    return task + frame + result + z_task;
}

zfn param_shadow(z_task: u32) u32 {
    @yield();
    return z_task + 1;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();

    const t1 = try @spawn(alloc, shadowed, .{10});
    defer t1.free(alloc);
    while (t1.state == .yielded) @resume(t1, {});
    if (t1.state.done != 50) return error.ShadowedValueMismatch;

    const t2 = try @spawn(alloc, param_shadow, .{7});
    defer t2.free(alloc);
    while (t2.state == .yielded) @resume(t2, {});
    if (t2.state.done != 8) return error.ParamShadowValueMismatch;
}

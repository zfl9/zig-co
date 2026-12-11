// A pure-tail merge moves the result store to the caller's `return`: the callee's `return
// undefined` becomes the merged block's value, and the wrapper's `@setRuntimeSafety(false)` decides
// whether that value is filled with `0xaa`. The callee's safety-on return no longer owns a store,
// so the poison the wrapper's result location held before the call survives.
//
// This is the one observable shading of the merge on an `undefined` value; defined values are
// unaffected. The non-merged twin is `tests/zfn-ret-safe-fill.zig`: there the callee's own `ret`
// owns the store, so its safety scope fills the slot even when the caller is safety-off.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

const poison: u32 = 0x5a5a5a5a;

zfn leaf() u32 {
    @yield();
    return undefined;
}

zfn wrapper() u32 {
    @setRuntimeSafety(false);
    return zcall leaf();
}

zfn root() u32 {
    var slot: u32 = poison;
    slot = zcall wrapper();
    return slot;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const task = try @spawn(heap.allocator(), root, .{});
    defer task.free(heap.allocator());
    while (task.state == .yielded) @resume(task, {});
    switch (task.state) {
        .done => |value| if (value != poison) return error.WantPoisonSurvived,
        else => return error.NotDone,
    }
}

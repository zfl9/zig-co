// A zfn's `return undefined` reaches the destination through the source return's safety tag, so
// the result bytes are the `0xaa` fill an ordinary function's `ret_safe` writes into its result
// slot -- not "no write at all", which is what a plain store of an `undefined` value lowers to in
// Debug. Expect: 0xaaaaaaaa.
//
// The destination is a local the callee fills directly (a store delivery): `slot` is written with
// `poison` before the `zcall`, the callee writes it from its own `return undefined` while parked
// across the suspension, and the caller reads the same slot back afterwards. The pre-call value is
// the observable: without the fill, Debug lowers the delivery to nothing, so `poison` comes back.
//
// The annotation drops the case from ReleaseFast/ReleaseSmall, where `Sema.analyzeRet` selects
// plain `.ret` and there is no safety fill to observe.
// mode-scope: safety-only
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

const poison: u32 = 0x5a5a5a5a;
const fill: u32 = 0xaaaaaaaa;

zfn yieldsUndefined() u32 {
    _ = @yield();
    return undefined;
}

zfn caller() u32 {
    var slot: u32 = poison;
    slot = zcall yieldsUndefined();
    return slot;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const task = try @spawn(alloc, caller, .{});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, {});
    switch (task.state) {
        .done => |value| if (value != fill) return error.NoSafetyFill,
        else => return error.NotDone,
    }
}

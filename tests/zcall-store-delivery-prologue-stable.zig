// A zcall result whose single consumer is a store, delivered straight into the destination: the
// callee writes the frame slot the caller later reads. Expect: 42.
//
// The delivery is admitted only when it can name the destination after the continuation label (see
// `compileStoreDestination` in `z_lowering.zig`), so this case is the one that keeps the
// frame-`alloc` arm of that question alive. The constant-address arm is
// `tests/zcall-store-delivery-global-target.zig`, and the parameter arm is
// `tests/zcall-store-delivery-param-target.zig`.
//
// `var a: u32` is promoted to a frame `locals` slot, and `rewriteStorage` re-points the `alloc`'s
// uses at the field pointer the prologue derives. That instruction sits in the entry block, which
// every drive re-enters, so it dominates every continuation -- handing the callee that address as
// its result location is sound, and the callee's write lands where the caller later reads.
//
// The lowering log for this shape is `call-result-placement: total=1 direct=1`, and the emitted
// entry block is where the destination comes from:
//
//   Entry:
//     %4 = getelementptr ... ptr %2, i32 0, i32 2   <- the `locals` slot for `a`
//   ZLabel1:
//     %13 = call fastcc i1 @idx(ptr %0, ptr %1, ptr %12, ptr %5)
//
// The other spellings of the same delivery carry exact-count pins in `check-placement-reach.py`.
// `compileStoreDestination` answers them in two more ways: a parameter's `.arg`
// (`zcall-store-delivery-param-target.zig`) is re-read from its frame slot, and a place the pass can
// derive again (a field projection off a promoted local, a `threadlocal` global's `runtime_nav_ptr`)
// is re-emitted after the label. The shapes that keep the caller-side slot are the ones whose place
// bottoms out in a loaded value (`...-derived-index.zig`, `...-derived-param-field.zig`).
// Expect: 42.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn idx(v: u32) u32 {
    @yield();
    return v;
}

zfn store_local() u32 {
    var a: u32 = 0;
    a = zcall idx(42);
    return a;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const t = try @spawn(heap.allocator(), store_local, .{});
    defer t.free(heap.allocator());
    while (t.state == .yielded) @resume(t, {});
    if (t.state != .done) return error.NotDone;
    if (t.state.done != 42) return error.BadResult;
}

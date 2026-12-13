// A `zcall` whose done path is a pure return skips its cancel guard: the callee has already written
// the result, the caller runs no code after the call, and the drive tail still turns a set flag into
// `.canceled`. The three admitted shapes are covered here: a scalar `ret`, a call whose result is
// delivered straight to the caller's result location (the `ret` only closes the body), and a
// zero-width `ret`. The `zcall-tail-cancel` gate reads this case's pre-optimization IR and asserts
// the three tail sites have no `task.canceling` load; `root_pure` is the positive control, because
// its continuation has more calls after the first site and therefore keeps the guard.
//
// The two store-delivery functions are negative controls: a filled store is not enough. `store_tail`
// assigns to a mutable local, so `return r` is a load plus `ret`; `store_tail_ptr` stores through a
// pointer and reads it back with a load. `CallTailShape.store_then_ret_load` admits only a filled
// store followed by `ret_load`, the emitter's no-store arm, so both keep the guard.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

const Empty = struct {};

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn scalar_child(v: u32) u32 {
    @yield();
    return v + 1;
}

zfn aggregate_child() [4]u8 {
    @yield();
    return .{ 1, 2, 3, 4 };
}

zfn empty_child() Empty {
    @yield();
    return .{};
}

// The identity `@as` in each tail is folded by Sema, so the AIR site is still the pure direct
// return this case pins; at the source level the return operand is the coercion node, which keeps
// the site on the ordinary `zcall` path. Site inlining is pinned by
// `tests/zfn-inline*.zig` instead. A `noinline` callee would also keep the site, but it
// additionally forbids LLVM inlining; the identity `@as` only suppresses the Sema-level inline.
zfn scalar_tail(v: u32) u32 {
    return @as(u32, zcall scalar_child(v));
}

zfn aggregate_tail() [4]u8 {
    return @as([4]u8, zcall aggregate_child());
}

zfn empty_tail() Empty {
    return @as(Empty, zcall empty_child());
}

zfn root_pure(v: u32) u32 {
    const first = zcall scalar_tail(v);
    _ = zcall aggregate_tail();
    _ = zcall empty_tail();
    return first;
}

// The result is delivered through a mutable local: the callee fills the store destination and the
// tail reads it back. A filled store is not enough; the return has to be a `ret_load` for
// `CallTailShape.store_then_ret_load`. Here `return r` is a load plus `ret`, so the guard stays.
zfn store_tail(v: u32) u32 {
    var r: u32 = 0;
    r = zcall scalar_child(v);
    return r;
}

// The store destination is a pointer the caller handed in. The callee fills it, but `return out.*`
// still emits a load of the pointer and a load of its pointee, so the continuation is not the
// `ret_load` that `CallTailShape.store_then_ret_load` admits; the guard stays.
var delivered: u32 = 0;

zfn store_tail_ptr(out: *u32, v: u32) u32 {
    out.* = zcall scalar_child(v);
    return out.*;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();

    const done = try @spawn(alloc, root_pure, .{41});
    while (done.state == .yielded) @resume(done, {});
    switch (done.state) {
        .done => |value| if (value != 42) return error.Want42,
        else => return error.WantDone,
    }
    done.free(alloc);

    const stored = try @spawn(alloc, store_tail, .{41});
    while (stored.state == .yielded) @resume(stored, {});
    switch (stored.state) {
        .done => |value| if (value != 42) return error.Want42Stored,
        else => return error.WantDoneStored,
    }
    stored.free(alloc);

    const directed = try @spawn(alloc, store_tail_ptr, .{ &delivered, 41 });
    while (directed.state == .yielded) @resume(directed, {});
    switch (directed.state) {
        .done => |value| if (value != 42) return error.Want42Directed,
        else => return error.WantDoneDirected,
    }
    if (delivered != 42) return error.WantDelivered;
    directed.free(alloc);

    const canceled = try @spawn(alloc, root_pure, .{7});
    @resume(canceled, {});
    switch (canceled.state) {
        .yielded => {},
        else => return error.WantYielded,
    }
    @cancel(canceled, {});
    while (canceled.state == .yielded) @resume(canceled, {});
    switch (canceled.state) {
        .canceled => {},
        else => return error.WantCanceled,
    }
    canceled.free(alloc);
}

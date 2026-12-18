// A `zcall` whose done path is a pure return skips its cancel guard: the callee has already written
// the result, the caller runs no code after the call, and the drive tail still turns a set flag into
// `.canceled`. Two shapes are admitted here: a caller-result delegated site whose continuation is a
// direct `ret`/`ret_safe` naming the site (scalar or aggregate), and a zero-width site whose
// continuation is that direct return or a terminal `ret_load`. The `zcall-tail-cancel` gate reads
// this case's pre-optimization IR and asserts those tail sites have no `task.canceling` load;
// `root_pure` is the positive control, because its continuation has more calls after the first site
// and therefore keeps the guard.
//
// The two store-tail functions are negative controls: a store result is loaded from the caller-side
// slot and copied by the source store in the caller tail, so the continuation contains caller
// instructions and both keep the guard. `store_tail` assigns to a mutable local and `return r`;
// `store_tail_ptr` stores through a pointer and reads it back with a load.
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

// The result is loaded from its caller-side slot and stored into a mutable local in the caller
// tail; `return r` is a load plus `ret`, so the continuation has caller instructions and the guard
// stays.
zfn store_tail(v: u32) u32 {
    var r: u32 = 0;
    r = zcall scalar_child(v);
    return r;
}

// The result is loaded from its caller-side slot and stored through the pointer in the caller tail;
// `return out.*` still emits a load of the pointer and its pointee, so the continuation has caller
// instructions and the guard stays.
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

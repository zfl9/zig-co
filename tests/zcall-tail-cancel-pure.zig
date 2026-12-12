// A `zcall` whose done path is a pure return skips its cancel guard: the callee has already written
// the result, the caller runs no code after the call, and the drive tail still turns a set flag into
// `.canceled`. The three return shapes are covered here: a scalar `ret`, an aggregate through
// `ret_load` (the callee writes the caller's result location through the delivered store), and a
// zero-width `ret`. The `zcall-tail-cancel` gate reads this case's pre-optimization IR and asserts
// the three tail sites have no `task.canceling` load; `root_pure` is the positive control, because
// its continuation has more calls after the first site and therefore keeps the guard.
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
// the site on the ordinary `zcall` path. The pure-tail merge is pinned by
// `tests/zfn-tail-inline*.zig` instead. A `noinline` callee would also keep the site, but it
// additionally forbids LLVM inlining; the identity `@as` only suppresses the Sema-level merge.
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

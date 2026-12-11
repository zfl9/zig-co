// A pure-tail `zcall` site merges its callee's body: the child frame, the parameter copies and the
// call disappear, and the callee's suspension points become the caller's. This case pins the
// authorized shapes and the values they produce: a leaf callee, a chain of pure-tail wrappers, a
// call with a `defer` in an already-exited block, and the three UserRet forms (error union, large
// aggregate, void). The `zfn-tail-inline` gate reads the pre-optimization IR and asserts that each
// merged wrapper no longer calls its callee, while the two denied shapes still do.
//
// The denied shapes are here for the other direction: a live `errdefer` at the site and a return
// type that differs from the callee's UserRet must stay on the ordinary path. Neither is a
// diagnostic; they simply do not merge.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

const Big = struct {
    a: u32,
    b: u32,
    c: u32,
    d: u32,
};

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

var exited_defer_ran: u32 = 0;
var errdefer_ran: bool = false;

zfn leaf(v: u32) u32 {
    @yield();
    return v + 1;
}

zfn leaf_wrapper(v: u32) u32 {
    return zcall leaf(v);
}

// Denied: the identity `@as` is folded by Sema, but at the source level the return's operand is
// the coercion node, not the site. The predicate is syntactic on purpose: it does not reason
// about whether a given coercion is the identity, so a caller written this way keeps the call.
zfn coerced_tail(v: u32) u32 {
    return @as(u32, zcall leaf(v));
}

// Denied: the callee carries `noinline`. The merge is a source-level rewrite of the caller, but
// honoring the callee's directive is the point of the boundary; the site stays a call.
noinline zfn noinline_leaf(v: u32) u32 {
    @yield();
    return v + 1;
}

zfn noinline_wrapper(v: u32) u32 {
    return zcall noinline_leaf(v);
}

zfn mid(v: u32) u32 {
    return zcall leaf(v + 1);
}

zfn top(v: u32) u32 {
    return zcall mid(v + 1);
}

zfn exited_defer(v: u32) u32 {
    {
        // The block exits before the site, so this defer is not in the site's live set and must not
        // block the merge. It still runs at the block's own exit.
        defer exited_defer_ran += 1;
    }
    return zcall leaf(v);
}

zfn eu_leaf(v: u32) error{OOM}!u32 {
    @yield();
    if (v == 0) return error.OOM;
    return v + 1;
}

zfn eu_wrapper(v: u32) error{OOM}!u32 {
    return zcall eu_leaf(v);
}

const Holder = struct {
    base: u32,

    zfn add(self: Holder, v: u32) u32 {
        @yield();
        return self.base + v;
    }
};

zfn method_wrapper(h: Holder, v: u32) u32 {
    return zcall h.add(v);
}

zfn generic_leaf(comptime T: type, v: T) T {
    @yield();
    return v;
}

zfn generic_wrapper(v: u32) u32 {
    return zcall generic_leaf(u32, v);
}

zfn big_leaf(v: u32) Big {
    @yield();
    return .{ .a = v, .b = v + 1, .c = v + 2, .d = v + 3 };
}

zfn big_wrapper(v: u32) Big {
    return zcall big_leaf(v);
}

zfn void_leaf(v: u32) void {
    @yield();
    _ = v;
}

zfn void_wrapper(v: u32) void {
    return zcall void_leaf(v);
}

// Denied: the errdefer is live at the site. The callee's UserRet matches, so this is exactly the
// shape that would become observable if the errdefer half of the predicate were dropped: on a
// cancel-driven error return the merged body would run the errdefer, while the ordinary path's
// cancel guard cuts before it.
zfn live_errdefer(v: u32) error{OOM}!u32 {
    errdefer errdefer_ran = true;
    return zcall eu_leaf(v);
}

// Denied: `error{OOM}!u32` widens to `anyerror!u32` at the wrapper's return. A merge would make
// the site stop being the return's operand, so the type identity is a precondition, not a
// convenience.
zfn widening_leaf(v: u32) error{OOM}!u32 {
    @yield();
    return v + 1;
}

zfn widening_wrapper(v: u32) anyerror!u32 {
    return zcall widening_leaf(v);
}

zfn run(v: u32) u32 {
    const a = zcall leaf_wrapper(v);
    const b = zcall top(v);
    const c = zcall exited_defer(v);
    const d = zcall eu_wrapper(v) catch 0;
    const d_err = zcall eu_wrapper(0) catch 0;
    const e = zcall big_wrapper(v);
    const f = zcall live_errdefer(v) catch 0;
    const g = zcall widening_wrapper(v) catch 0;
    const h = zcall generic_wrapper(v);
    const i = zcall coerced_tail(v);
    const j = zcall noinline_wrapper(v);
    const k = zcall method_wrapper(.{ .base = v }, v);
    zcall void_wrapper(v);
    return a + b + c + d + d_err + e.a + e.b + e.c + e.d + f + g + h + i + j + k;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();

    const task = try @spawn(alloc, run, .{10});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, {});
    switch (task.state) {
        .done => |value| if (value != 166) return error.Want166,
        else => return error.WantDone,
    }
    if (exited_defer_ran != 1) return error.ExitedDeferMustRun;
    if (errdefer_ran) return error.ErrdeferMustNotRun;
}

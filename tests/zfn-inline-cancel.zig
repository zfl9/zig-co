// Cancellation crosses an inlined body unchanged: the suspension point is the callee's, the
// guard that cuts the caller's tail is the site's (now inside the inlined body), and the drive tail
// still turns a set flag into `.canceled`. This case pins three shapes:
//   * a leaf callee in an inline wrapper, where the leaf observes `@task().canceling` after its
//     yield and reports it through a global;
//   * a compositor callee with two sites, where the first site's guard must cut the whole inlined
//     tail (the side effect between the sites must not run);
//   * a site with a live `errdefer`, which is denied the inline: its guard is what keeps the errdefer
//     from running on the cancel path, and the error the canceled leaf returns must stay dead;
//   * a `const` alias whose tail still runs caller code, which is denied the inline: its site's
//     guard is what cuts that store on the cancel path, and the emitted-interval scan is what
//     keeps the site a call.
//   * a `defer` declared after the site, denied for the same reason and through a different door:
//     the `defer` statement emits nothing into the tail the scan reads, while its body's
//     instructions do land there, so the cancel path keeps the guard that skips the defer.
// The `zfn-inline` gate reads the pre-optimization IR: the first two wrappers must not call
// their callees, and the denied sites must.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

var cancel_leaf_saw: bool = false;

zfn cancel_leaf(v: u32) u32 {
    @yield();
    if (@task().canceling) {
        cancel_leaf_saw = true;
        return v + 100;
    }
    return v + 1;
}

zfn cancel_wrapper(v: u32) u32 {
    return zcall cancel_leaf(v);
}

zfn cancel_root(v: u32) u32 {
    return zcall cancel_wrapper(v);
}

var comp_after_first: u32 = 0;

zfn comp_leaf(v: u32) u32 {
    @yield();
    if (@task().canceling) return v + 100;
    return v + 1;
}

zfn comp(v: u32) u32 {
    const a = zcall comp_leaf(v);
    // Between the two sites: the first site's done-path guard owns this statement when the task is
    // canceling, and the inlined body must not run it.
    comp_after_first += 1;
    const b = zcall comp_leaf(a);
    return a + b;
}

zfn comp_wrapper(v: u32) u32 {
    return zcall comp(v);
}

zfn comp_root(v: u32) u32 {
    return zcall comp_wrapper(v);
}

var errdefer_ran: bool = false;

zfn cancel_eu_leaf(v: u32) anyerror!u32 {
    @yield();
    if (@task().canceling) return error.CANCELED;
    return v + 1;
}

zfn cancel_errdefer(v: u32) anyerror!u32 {
    errdefer errdefer_ran = true;
    return zcall cancel_eu_leaf(v);
}

zfn errdefer_root(v: u32) u32 {
    const r = zcall cancel_errdefer(v) catch 0;
    return r;
}

var alias_store_ran: u32 = 0;
var tail_defer_ran: u32 = 0;

// Denied the inline: the `const` alias keeps `return r`'s operand equal to the site ref, but the
// store stands between the site and the return. Inlining would delete this site's cancel guard and
// run the store on the cancel path, so the shape must stay a call.
zfn alias_store(v: u32) u32 {
    const r = zcall cancel_leaf(v);
    alias_store_ran += 1;
    return r;
}

zfn alias_store_root(v: u32) u32 {
    return zcall alias_store(v);
}

// Denied the inline: the `defer` is declared after the site, and a `defer` statement emits nothing
// into the enclosing body's instruction list -- its body becomes a range in `astgen.extra`. What the
// interval does see is that body's own instructions. Inlining would delete the site's cancel guard,
// so a canceled drive would reach the caller's exit and run this defer.
zfn defer_tail(v: u32) u32 {
    const r = zcall cancel_leaf(v);
    defer tail_defer_ran +%= 1;
    return r;
}

zfn defer_tail_root(v: u32) u32 {
    return zcall defer_tail(v);
}

fn driveToDone(task: *@Task()) !u32 {
    while (task.state == .yielded) @resume(task, {});
    return switch (task.state) {
        .done => |value| value,
        else => error.WantDone,
    };
}

fn driveCanceled(task: *@Task()) !void {
    while (task.state == .yielded) @resume(task, {});
    if (task.state != .canceled) return error.WantCanceled;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();

    // A normal run first, so the canceled run below is not the only shape that proves the value.
    {
        const task = try @spawn(alloc, cancel_root, .{10});
        defer task.free(alloc);
        if (try driveToDone(task) != 11) return error.CancelRootWant11;
    }
    {
        const task = try @spawn(alloc, cancel_root, .{10});
        defer task.free(alloc);
        if (task.state != .yielded) return error.WantParked;
        @cancel(task, {});
        try driveCanceled(task);
        if (!cancel_leaf_saw) return error.CancelMustReachLeaf;
    }

    {
        const task = try @spawn(alloc, comp_root, .{10});
        defer task.free(alloc);
        if (try driveToDone(task) != 23) return error.CompRootWant23;
        if (comp_after_first != 1) return error.CompAfterFirstWant1;
    }
    comp_after_first = 0;
    {
        const task = try @spawn(alloc, comp_root, .{10});
        defer task.free(alloc);
        if (task.state != .yielded) return error.WantParked;
        @cancel(task, {});
        try driveCanceled(task);
        if (comp_after_first != 0) return error.CompTailMustBeCut;
    }

    {
        const task = try @spawn(alloc, errdefer_root, .{10});
        defer task.free(alloc);
        if (try driveToDone(task) != 11) return error.ErrdeferRootWant11;
        if (errdefer_ran) return error.ErrdeferNormalMustNotRun;
    }
    {
        const task = try @spawn(alloc, errdefer_root, .{10});
        defer task.free(alloc);
        if (task.state != .yielded) return error.WantParked;
        @cancel(task, {});
        try driveCanceled(task);
        if (errdefer_ran) return error.ErrdeferCancelMustNotRun;
    }

    alias_store_ran = 0;
    {
        const task = try @spawn(alloc, alias_store_root, .{10});
        defer task.free(alloc);
        if (try driveToDone(task) != 11) return error.AliasStoreWant11;
        if (alias_store_ran != 1) return error.AliasStoreNormalMustRun;
    }
    alias_store_ran = 0;
    {
        const task = try @spawn(alloc, alias_store_root, .{10});
        defer task.free(alloc);
        if (task.state != .yielded) return error.WantParked;
        @cancel(task, {});
        try driveCanceled(task);
        if (alias_store_ran != 0) return error.AliasStoreTailMustBeCut;
    }

    tail_defer_ran = 0;
    {
        const task = try @spawn(alloc, defer_tail_root, .{10});
        defer task.free(alloc);
        if (try driveToDone(task) != 11) return error.DeferTailWant11;
        if (tail_defer_ran != 1) return error.DeferTailNormalMustRun;
    }
    tail_defer_ran = 0;
    {
        const task = try @spawn(alloc, defer_tail_root, .{10});
        defer task.free(alloc);
        if (task.state != .yielded) return error.WantParked;
        @cancel(task, {});
        try driveCanceled(task);
        if (tail_defer_ran != 0) return error.DeferTailCancelMustBeCut;
    }
}

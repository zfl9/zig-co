// Cancellation crosses a merged pure-tail body unchanged: the suspension point is the callee's,
// the guard that cuts the caller's tail is the site's (now inside the merged body), and the drive
// tail still turns a set flag into `.canceled`. This case pins three shapes:
//   * a leaf callee in a pure-tail wrapper, where the leaf observes `@task().canceling` after its
//     yield and reports it through a global;
//   * a compositor callee with two sites, where the first site's guard must cut the whole merged
//     tail (the side effect between the sites must not run);
//   * a site with a live `errdefer`, which is denied the merge: its guard is what keeps the errdefer
//     from running on the cancel path, and the error the canceled leaf returns must stay dead.
// The `zfn-tail-inline` gate reads the pre-optimization IR: the first two wrappers must not call
// their callees, and the denied site must.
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
    // canceling, and the merged body must not run it.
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
}

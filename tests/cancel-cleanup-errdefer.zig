// A cancel cleanup runs the error-exit cleanup set: the live plain defers and the live errdefers
// are cloned together in scope order, and an `errdefer |err|` capture in that clone is the
// synthetic error value `error.ZTaskCanceled` typed as the single-element set
// `error{ZTaskCanceled}`. This case pins the observable half on a non-error-union composition
// (and one error-union ordinary error path): ownership transfer, local values observed by the
// cleanup, nested order with mixed plain/errdefer, capture identity and compile-time branches,
// a strict `switch (err)` whose only case is `ZTaskCanceled`, the `zfor` header site, and a leaf
// whose own errdefer stays tied to real error returns.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn leaf(v: u32) u32 {
    @yield();
    return v + 1;
}

var g_released: u32 = 0;
var g_released_value: u32 = 0;
var g_transferred: u32 = 0;
var g_ownership_tail: u32 = 0;

zfn ownership_worker(v: u32) u32 {
    var token: u32 = v;
    errdefer {
        g_released_value = token;
        g_released += 1;
    }
    token = v * 2;
    const r = zcall leaf(v);
    g_transferred += 1;
    g_ownership_tail += 1;
    return r + token;
}

var g_capture_runs: u32 = 0;
var g_capture_kind: u32 = 0;
var g_capture_eq_cancel: u32 = 0;
var g_capture_eq_other: u32 = 0;
var g_capture_name_ok: u32 = 0;
var g_capture_tail: u32 = 0;

zfn capture_worker(v: u32) u32 {
    errdefer |err| {
        comptime {
            if (@TypeOf(err) != error{ZTaskCanceled}) @compileError("cleanup capture set must be singleton ZTaskCanceled");
            if (err != error.ZTaskCanceled) @compileError("cleanup err must equal ZTaskCanceled");
            if (err == error.OtherError) @compileError("cleanup err must not equal OtherError");
        }
        if (@TypeOf(err) == error{ZTaskCanceled}) {
            g_capture_kind = 1;
        } else {
            g_capture_kind = 2;
        }
        if (err == error.ZTaskCanceled) g_capture_eq_cancel += 1;
        if (err == error.OtherError) g_capture_eq_other += 1;
        if (std.mem.eql(u8, @errorName(err), "ZTaskCanceled")) g_capture_name_ok += 1;
        g_capture_runs += 1;
    }
    const r = zcall leaf(v);
    g_capture_tail += 1;
    return r + 1;
}

var g_switch_case: u32 = 0;

zfn switch_worker(v: u32) u32 {
    errdefer |err| {
        // No else: the operand set is exactly `error{ZTaskCanceled}`, so this single case is
        // exhaustive. A wider capture set would make the switch a compile error here.
        switch (err) {
            error.ZTaskCanceled => g_switch_case += 1,
        }
    }
    return zcall leaf(v);
}

var g_order: [16]u8 = undefined;
var g_order_len: usize = 0;

fn note(ch: u8) void {
    if (g_order_len >= g_order.len) @panic("order log overflow");
    g_order[g_order_len] = ch;
    g_order_len += 1;
}

zfn order_leaf() u32 {
    defer note('L');
    errdefer note('X');
    @yield();
    if (@task().canceling) return 9001;
    return 7;
}

zfn order_middle() u32 {
    errdefer note('e');
    defer note('d');
    errdefer note('f');
    const r = zcall order_leaf();
    note('T');
    return r + 1;
}

zfn order_outer() u32 {
    errdefer note('O');
    defer note('D');
    const r = zcall order_middle();
    note('U');
    return r + 2;
}

var g_err_runs: u32 = 0;
var g_err_kind: u32 = 0;
var g_err_eq_cancel: u32 = 0;
var g_err_eq_bad: u32 = 0;
var g_err_name_bad: u32 = 0;
var g_err_name_cancel: u32 = 0;
var g_sw_bad: u32 = 0;
var g_sw_cancel: u32 = 0;
var g_sw_else: u32 = 0;

zfn error_leaf() error{Bad}!u32 {
    @yield();
    return error.Bad;
}

zfn error_worker() error{Bad}!u32 {
    errdefer |err| {
        if (@TypeOf(err) == error{ZTaskCanceled}) {
            g_err_kind = 1;
        } else if (@TypeOf(err) == error{Bad}) {
            g_err_kind = 2;
        } else {
            @panic("unexpected errdefer capture set");
        }
        if (err == error.ZTaskCanceled) g_err_eq_cancel += 1;
        if (err == error.Bad) g_err_eq_bad += 1;
        if (std.mem.eql(u8, @errorName(err), "Bad")) g_err_name_bad += 1;
        if (std.mem.eql(u8, @errorName(err), "ZTaskCanceled")) g_err_name_cancel += 1;
        // The cross-site spelling: widen first, then handle both real and synthetic errors.
        switch (@as(anyerror, err)) {
            error.Bad => g_sw_bad += 1,
            error.ZTaskCanceled => g_sw_cancel += 1,
            else => g_sw_else += 1,
        }
        g_err_runs += 1;
    }
    return zcall error_leaf();
}

zfn error_root() u32 {
    return zcall error_worker() catch 0;
}

var g_static_runs: u32 = 0;
var g_static_kind: u32 = 0;
var g_static_bad: u32 = 0;
var g_static_cancel: u32 = 0;

zfn leaf_u32(v: u32) u32 {
    @yield();
    return v + 1;
}

zfn static_error_worker(flag: bool) error{Bad}!u32 {
    errdefer |err| {
        comptime {
            if (@TypeOf(err) == error{ZTaskCanceled}) {
                if (err != error.ZTaskCanceled) @compileError("cancel site must equal ZTaskCanceled");
            } else if (@TypeOf(err) == error{Bad}) {
                if (err != error.Bad) @compileError("static error site must equal Bad");
            } else {
                @compileError("unexpected capture set");
            }
        }
        if (@TypeOf(err) == error{ZTaskCanceled}) {
            g_static_kind = 1;
        } else {
            g_static_kind = 2;
        }
        if (err == error.Bad) g_static_bad += 1;
        if (err == error.ZTaskCanceled) g_static_cancel += 1;
        g_static_runs += 1;
    }
    if (flag) {
        _ = zcall leaf_u32(1);
        return error.Bad;
    }
    return 7;
}

zfn static_error_root(flag: bool) u32 {
    _ = zcall static_error_worker(flag) catch 0;
    return 0;
}

var g_for_calls: u32 = 0;
var g_for_body: u32 = 0;
var g_for_cleanup: u32 = 0;

const Resource = struct {
    left: u32,

    zfn next(self: *Resource) ?u32 {
        g_for_calls += 1;
        @yield();
        if (self.left == 0) return null;
        self.left -= 1;
        return self.left;
    }
};

zfn zfor_worker() u32 {
    var total: u32 = 0;
    {
        var it = Resource{ .left = 3 };
        errdefer g_for_cleanup += 1;
        zfor (&it) |value| {
            g_for_body += 1;
            total += value;
        }
    }
    return total;
}

fn driveDone(task: *@Task()) !u32 {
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

    // Ownership transfer: the normal path transfers ownership and never runs the errdefer; the
    // cancel path cuts the tail and runs it exactly once, reading the last local write before the
    // call.
    {
        const task = try @spawn(alloc, ownership_worker, .{21});
        defer task.free(alloc);
        if (try driveDone(task) != 64) return error.OwnershipNormalWrong;
        if (g_released != 0 or g_released_value != 0) return error.OwnershipErrdeferNormalRan;
        if (g_transferred != 1 or g_ownership_tail != 1) return error.OwnershipNormalTail;
    }
    g_released = 0;
    g_released_value = 0;
    g_transferred = 0;
    g_ownership_tail = 0;
    {
        const task = try @spawn(alloc, ownership_worker, .{21});
        defer task.free(alloc);
        if (task.state != .yielded) return error.WantParked;
        @cancel(task, {});
        try driveCanceled(task);
        if (g_released != 1 or g_released_value != 42) return error.OwnershipCancelWrong;
        if (g_transferred != 0 or g_ownership_tail != 0) return error.OwnershipCancelTailRan;
    }

    // Capture identity on the non-error-union composition: only the cancel cleanup expansion
    // exists, and its `err` is the single-element `error{ZTaskCanceled}` constant.
    {
        const task = try @spawn(alloc, capture_worker, .{7});
        defer task.free(alloc);
        if (try driveDone(task) != 9) return error.CaptureNormalWrong;
        if (g_capture_runs != 0 or g_capture_tail != 1) return error.CaptureNormalErrdeferRan;
    }
    g_capture_runs = 0;
    g_capture_kind = 0;
    g_capture_eq_cancel = 0;
    g_capture_eq_other = 0;
    g_capture_name_ok = 0;
    g_capture_tail = 0;
    {
        const task = try @spawn(alloc, capture_worker, .{7});
        defer task.free(alloc);
        if (task.state != .yielded) return error.WantParked;
        @cancel(task, {});
        try driveCanceled(task);
        if (g_capture_tail != 0) return error.CaptureTailRan;
        if (g_capture_runs != 1) return error.CaptureErrdeferNotRunOnce;
        if (g_capture_kind != 1) return error.CaptureTypeNotSingleton;
        if (g_capture_eq_cancel != 1) return error.CaptureEqCancelNotFoldedTrue;
        if (g_capture_eq_other != 0) return error.CaptureEqOtherNotFoldedFalse;
        if (g_capture_name_ok != 1) return error.CaptureNameWrong;
    }

    // A switch whose only case is `error.ZTaskCanceled` is exhaustive exactly because the capture
    // set is that singleton.
    {
        const task = try @spawn(alloc, switch_worker, .{5});
        defer task.free(alloc);
        if (try driveDone(task) != 6) return error.SwitchNormalWrong;
        if (g_switch_case != 0) return error.SwitchErrdeferNormalRan;
    }
    g_switch_case = 0;
    {
        const task = try @spawn(alloc, switch_worker, .{5});
        defer task.free(alloc);
        if (task.state != .yielded) return error.WantParked;
        @cancel(task, {});
        try driveCanceled(task);
        if (g_switch_case != 1) return error.SwitchCancelWrong;
    }

    // Nested unwind order: the leaf's plain defer runs at its cooperative return and its errdefer
    // stays inert; each compositor's cleanup runs its live plain/errdefer set innermost-first and
    // reverse declaration order; no tail runs.
    g_order_len = 0;
    {
        const task = try @spawn(alloc, order_outer, .{});
        defer task.free(alloc);
        if (task.state != .yielded) return error.WantParked;
        @cancel(task, {});
        try driveCanceled(task);
        const want = "LfdeDO";
        if (g_order_len != want.len) return error.OrderLength;
        for (want, 0..) |ch, index| {
            if (g_order[index] != ch) return error.OrderWrong;
        }
    }

    // Same `errdefer |err|` statement expands independently at the ordinary error exit and at the
    // cancel cleanup: the ordinary expansion captures `error{Bad}`, the cleanup expansion captures
    // `error{ZTaskCanceled}`, and both compile-time equality checks fold to their expected values.
    {
        const task = try @spawn(alloc, error_root, .{});
        defer task.free(alloc);
        if (try driveDone(task) != 0) return error.ErrorNormalWrong;
        if (g_err_runs != 1 or g_err_kind != 2) return error.ErrorNormalCaptureWrong;
        if (g_err_eq_bad != 1 or g_err_eq_cancel != 0) return error.ErrorNormalEqWrong;
        if (g_err_name_bad != 1 or g_err_name_cancel != 0) return error.ErrorNormalNameWrong;
        if (g_sw_bad != 1 or g_sw_cancel != 0 or g_sw_else != 0) return error.ErrorNormalSwitchWrong;
    }
    g_err_runs = 0;
    g_err_kind = 0;
    g_err_eq_cancel = 0;
    g_err_eq_bad = 0;
    g_err_name_bad = 0;
    g_err_name_cancel = 0;
    g_sw_bad = 0;
    g_sw_cancel = 0;
    g_sw_else = 0;
    {
        const task = try @spawn(alloc, error_root, .{});
        defer task.free(alloc);
        if (task.state != .yielded) return error.WantParked;
        @cancel(task, {});
        try driveCanceled(task);
        if (g_err_runs != 1 or g_err_kind != 1) return error.ErrorCancelCaptureWrong;
        if (g_err_eq_bad != 0 or g_err_eq_cancel != 1) return error.ErrorCancelEqWrong;
        if (g_err_name_bad != 0 or g_err_name_cancel != 1) return error.ErrorCancelNameWrong;
        if (g_sw_bad != 0 or g_sw_cancel != 1 or g_sw_else != 0) return error.ErrorCancelSwitchWrong;
    }

    // A statically known `return error.Bad` site also binds a compile-time error constant, with
    // its own singleton set `error{Bad}`; the same errdefer statement at the zcall site's cancel
    // cleanup binds `error{ZTaskCanceled}`. The comptime block proves both constants fold to the
    // expected true/false comparisons in their respective expansions.
    {
        const task = try @spawn(alloc, static_error_root, .{true});
        defer task.free(alloc);
        if (try driveDone(task) != 0) return error.StaticErrorNormalWrong;
        if (g_static_runs != 1 or g_static_kind != 2) return error.StaticErrorNormalCaptureWrong;
        if (g_static_bad != 1 or g_static_cancel != 0) return error.StaticErrorNormalEqWrong;
    }
    g_static_runs = 0;
    g_static_kind = 0;
    g_static_bad = 0;
    g_static_cancel = 0;
    {
        const task = try @spawn(alloc, static_error_root, .{true});
        defer task.free(alloc);
        if (task.state != .yielded) return error.WantParked;
        @cancel(task, {});
        try driveCanceled(task);
        if (g_static_runs != 1 or g_static_kind != 1) return error.StaticErrorCancelCaptureWrong;
        if (g_static_bad != 0 or g_static_cancel != 1) return error.StaticErrorCancelEqWrong;
    }

    // `zfor` condition site: the errdefer live at the loop header is cloned into the site's cancel
    // cleanup; the loop body never runs after cancellation.
    {
        const task = try @spawn(alloc, zfor_worker, .{});
        defer task.free(alloc);
        if (try driveDone(task) != 3) return error.ZForNormalWrong;
        if (g_for_body != 3 or g_for_cleanup != 0) return error.ZForNormalCleanupRan;
    }
    g_for_calls = 0;
    g_for_body = 0;
    g_for_cleanup = 0;
    {
        const task = try @spawn(alloc, zfor_worker, .{});
        defer task.free(alloc);
        if (task.state != .yielded) return error.WantParked;
        @cancel(task, {});
        try driveCanceled(task);
        if (g_for_calls != 1) return error.ZForNextCalled;
        if (g_for_body != 0) return error.ZForBodyRan;
        if (g_for_cleanup != 1) return error.ZForCleanupMissing;
    }
}

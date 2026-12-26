// Same `errdefer |err|` site reached by two independent expansions: an ordinary error return and a
// cancel cleanup. The spawn target returns an error union, so the ordinary run must deliver the
// real error unchanged while the canceled run must end `.canceled` and never deliver the error.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = error{Bad}!u32;
    pub const ResumeArg = void;
};

var g_runs: u32 = 0;
var g_kind: u32 = 0;
var g_bad: u32 = 0;
var g_cancel: u32 = 0;

zfn leaf() error{Bad}!u32 {
    @yield();
    return error.Bad;
}

zfn worker() error{Bad}!u32 {
    errdefer |err| {
        if (@TypeOf(err) == error{Bad}) {
            g_kind = 2;
        } else if (@TypeOf(err) == error{ZTaskCanceled}) {
            g_kind = 1;
        } else {
            @panic("unexpected errdefer capture set");
        }
        if (err == error.Bad) g_bad += 1;
        if (err == error.ZTaskCanceled) g_cancel += 1;
        g_runs += 1;
    }
    return zcall leaf();
}

fn driveCanceled(task: *@Task()) !void {
    while (task.state == .yielded) @resume(task, {});
    if (task.state != .canceled) return error.WantCanceled;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();

    {
        const task = try @spawn(alloc, worker, .{});
        defer task.free(alloc);
        while (task.state == .yielded) @resume(task, {});
        if (task.state != .done) return error.WantDone;
        if (task.state.done != error.Bad) return error.WantBad;
        if (g_runs != 1 or g_kind != 2) return error.OrdinaryCaptureWrong;
        if (g_bad != 1 or g_cancel != 0) return error.OrdinaryEqualityWrong;
    }
    g_runs = 0;
    g_kind = 0;
    g_bad = 0;
    g_cancel = 0;
    {
        const task = try @spawn(alloc, worker, .{});
        defer task.free(alloc);
        if (task.state != .yielded) return error.WantParked;
        @cancel(task, {});
        try driveCanceled(task);
        if (g_runs != 1 or g_kind != 1) return error.CancelCaptureWrong;
        if (g_bad != 0 or g_cancel != 1) return error.CancelEqualityWrong;
    }
}

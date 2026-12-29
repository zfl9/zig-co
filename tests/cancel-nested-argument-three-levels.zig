// A three-level nested argument `zcall f(zcall g(zcall h(5)))` with one cancel cut per level.
// Nested arguments split innermost first (`h` delivers before `g`'s setup, `g` before `f`'s),
// giving three park points: at `h` no defer has run; at `g` `h`'s defer ran; at `f` `h`'s and `g`'s
// defers ran and only `f`'s has not. Defers run in callee return order, no caller tail runs, and
// the expression value is never materialized.
//
// Pinned: the normal run completes 1,060 in 4 drives with all three defers run; each cancel ends
// `.canceled` with the accumulated defer counts and `g_tail == 0`.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

var g_tail: u32 = 0;
var g_defer_h: u32 = 0;
var g_defer_g: u32 = 0;
var g_defer_f: u32 = 0;

// Innermost first: h returns v + 1, g returns v + 100, f returns v * 10.
zfn h(v: u32) u32 {
    defer g_defer_h += 1;
    @yield();
    return v + 1;
}

zfn g(v: u32) u32 {
    defer g_defer_g += 1;
    @yield();
    return v + 100;
}

zfn f(v: u32) u32 {
    defer g_defer_f += 1;
    @yield();
    return v * 10;
}

/// `f(g(h(5)))` = `f(g(6))` = `f(106)` = 1060. Three suspension points, so three parks and four
/// drives; each level's argument is the value the level below delivered.
zfn nested() u32 {
    const x = zcall f(zcall g(zcall h(5)));
    g_tail += 1;
    return x;
}

fn reset() void {
    g_tail = 0;
    g_defer_h = 0;
    g_defer_g = 0;
    g_defer_f = 0;
}

const DeferCounts = struct { h: u32, g: u32, f: u32, tail: u32 };

fn counts() DeferCounts {
    return .{ .h = g_defer_h, .g = g_defer_g, .f = g_defer_f, .tail = g_tail };
}

fn expectCounts(want: DeferCounts) !void {
    const got = counts();
    if (got.h != want.h or got.g != want.g or got.f != want.f or got.tail != want.tail) {
        std.debug.print("counts h={d} g={d} f={d} tail={d}, want h={d} g={d} f={d} tail={d}\n", .{
            got.h, got.g, got.f, got.tail, want.h, want.g, want.f, want.tail,
        });
        return error.DeferCountMismatch;
    }
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();

    // Completion: the drive schedule the cancel runs below index into. Four drives means spawn plus
    // three resumes, one per level, which is what makes n = 0, 1 and 2 address the three park points.
    {
        reset();
        const task = try @spawn(alloc, nested, .{});
        var drives: u32 = 1;
        while (task.state == .yielded) : (drives += 1) @resume(task, {});
        switch (task.state) {
            .done => |value| {
                if (value != 1060) return error.Want1060;
                if (drives != 4) return error.WantFourDrives;
            },
            else => return error.WantDone,
        }
        try expectCounts(.{ .h = 1, .g = 1, .f = 1, .tail = 1 });
        task.free(alloc);
    }

    // The three park points, in evaluation order. `n` resumes are taken before the cancel, so the
    // cancel lands on the level whose setup was entered last.
    const ParkPoint = struct {
        resumes: u32,
        /// The level parked when the cancel was issued, for the failure message only.
        level: []const u8,
        /// Which levels had already returned normally, hence which defers had run.
        want: DeferCounts,
    };
    for ([_]ParkPoint{
        // Parked at h: nothing delivered yet, so only h -- woken by the cancel drive -- runs its defer.
        .{ .resumes = 0, .level = "h", .want = .{ .h = 1, .g = 0, .f = 0, .tail = 0 } },
        // Parked at g: h returned on the previous drive, so h's defer ran before the cancel.
        .{ .resumes = 1, .level = "g", .want = .{ .h = 1, .g = 1, .f = 0, .tail = 0 } },
        // Parked at f: both inner levels returned; only f is woken by the cancel.
        .{ .resumes = 2, .level = "f", .want = .{ .h = 1, .g = 1, .f = 1, .tail = 0 } },
    }) |point| {
        reset();
        const task = try @spawn(alloc, nested, .{});
        var taken: u32 = 0;
        while (taken < point.resumes) : (taken += 1) {
            if (task.state != .yielded) return error.CancelProbeNotParked;
            @resume(task, {});
        }
        if (task.state != .yielded) return error.CancelProbeNotParked;
        @cancel(task, {});
        while (task.state == .yielded) @resume(task, {});
        if (task.state != .canceled) {
            std.debug.print("parked at {s}: final state {s}\n", .{ point.level, @tagName(task.state) });
            return error.WantCanceled;
        }
        expectCounts(point.want) catch |err| {
            std.debug.print("parked at {s}: ", .{point.level});
            return err;
        };
        task.free(alloc);
    }

    std.debug.print("ok cancel-nested-argument-three-levels: value=1060 drives=4 parks=3\n", .{});
}

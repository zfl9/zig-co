// A three-level nested argument: `zcall f(zcall g(zcall h(5)))` with one cancel cut per level.
//
// The nested argument is a different split shape from sibling sites
// (`tests/cancel-two-sites-one-expression.zig`). A sibling pair is split left to right -- each site is
// a member of the same body, so the second site's setup follows the first site's guard. A nested
// argument is split innermost first: the argument expression is a value the outer site's setup
// needs, so `h` runs and delivers before `g`'s setup runs, and `g` delivers before `f`'s setup. AIR
// shows the three guards as three separate labels (8, 11 and 14 for `h`, `g` and `f` here), each
// branching to the shared done exit, with the three setup sequences in evaluation order between
// them. Spec §2.3 states the rule as "a consumer with several suspends is split iteratively, and
// the evaluation order is preserved".
//
// That gives three distinct places for a cancel to land, and each cuts a different amount:
//
//   * parked at `h` -- nothing has delivered, so no level's defer has run yet;
//   * parked at `g` -- `h` returned normally on an earlier drive, so only its defer has run;
//   * parked at `f` -- `h` and `g` both returned, so both their defers have run and only `f`'s
//     has not.
//
// The invariant across all three is that the defers run in the order the callees return, never in
// the order the cancel unwinds, and that no tail of the caller runs. The value `f` would have
// consumed never becomes visible: the cut removes the `add` and the store the expression feeds.
//
// Drive counts are part of the pin because they are what makes the three park points addressable at
// all: spawn drives once, so `h` parks there, and each `@resume` advances exactly one level.
// Pinned (2026-11-14): the normal run completes 1,060 in 4 drives with all three defers run; the
// three cancel runs all end `.canceled` with the defer counts above and `g_tail == 0`.
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

var g_tail: u32 = 0;
var g_defer_h: u32 = 0;
var g_defer_g: u32 = 0;
var g_defer_f: u32 = 0;

// Innermost first: h returns v + 1, g returns v + 100, f returns v * 10.
zfn h(v: u32) u32 {
    defer g_defer_h += 1;
    _ = @yield();
    return v + 1;
}

zfn g(v: u32) u32 {
    defer g_defer_g += 1;
    _ = @yield();
    return v + 100;
}

zfn f(v: u32) u32 {
    defer g_defer_f += 1;
    _ = @yield();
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
    var gpa: std.heap.GeneralPurposeAllocator(.{}) = .{};
    defer _ = gpa.deinit();
    const alloc = gpa.allocator();

    // Completion: the drive schedule the cancel runs below index into. Four drives means spawn plus
    // three resumes, one per level, which is what makes n = 0, 1 and 2 address the three park points.
    {
        reset();
        const rt = try @spawn(alloc, nested, .{});
        var drives: u32 = 1;
        while (rt.state == .yielded) : (drives += 1) @resume(rt, .{});
        switch (rt.state) {
            .done => |value| {
                if (value != 1060) return error.Want1060;
                if (drives != 4) return error.WantFourDrives;
            },
            else => return error.WantDone,
        }
        try expectCounts(.{ .h = 1, .g = 1, .f = 1, .tail = 1 });
        rt.free(alloc);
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
        const rt = try @spawn(alloc, nested, .{});
        var taken: u32 = 0;
        while (taken < point.resumes) : (taken += 1) {
            if (rt.state != .yielded) return error.CancelProbeNotParked;
            @resume(rt, .{});
        }
        if (rt.state != .yielded) return error.CancelProbeNotParked;
        @cancel(rt, .{});
        while (rt.state == .yielded) @resume(rt, .{});
        if (rt.state != .canceled) {
            std.debug.print("parked at {s}: final state {s}\n", .{ point.level, @tagName(rt.state) });
            return error.WantCanceled;
        }
        expectCounts(point.want) catch |err| {
            std.debug.print("parked at {s}: ", .{point.level});
            return err;
        };
        rt.free(alloc);
    }

    std.debug.print("ok cancel-nested-arg-three-levels: value=1060 drives=4 parks=3\n", .{});
}

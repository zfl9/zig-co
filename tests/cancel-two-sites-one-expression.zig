// A cancel landing on the second of two sibling zcall sites in `zcall f(1) + zcall g(2)`: each
// site has its own continuation, result location, and cancel guard, and the `add` stands after the
// second guard. A cancel at the first site never reaches the second; a cancel at the second keeps
// the first site's delivered result readable (the cut removes caller code, not storage) and the
// expression value is never bound. A defer registered after the sites is not in either cleanup
// set; an earlier defer is. Callee defers follow their own return paths: `f` already ran its
// defer, `g` runs its on the cancel-driven cooperative return.
//
// Pinned: `g_*_tail` stay 0, the second-site cleanup reads 30 (f(3) * 10), both terminal states
// are `.canceled`.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

var g_a_tail: u32 = 0;
var g_a_leaf_defer: u32 = 0;

var g_b_tail: u32 = 0;
var g_b_outer_defer: u32 = 0;
var g_b_cleanup_saw: u32 = 0;
var g_b_after_defer: u32 = 0;
var g_b_leaf_f_defer: u32 = 0;
var g_b_leaf_g_defer: u32 = 0;

zfn f(v: u32) u32 {
    @yield();
    return v * 10;
}

zfn g(v: u32) u32 {
    @yield();
    return v + 100;
}

zfn leaf_a(v: u32) u32 {
    defer g_a_leaf_defer += 1;
    @yield();
    return v * 10;
}

zfn leaf_f(v: u32) u32 {
    defer g_b_leaf_f_defer += 1;
    @yield();
    return v * 10;
}

zfn leaf_g(v: u32) u32 {
    defer g_b_leaf_g_defer += 1;
    @yield();
    return v + 100;
}

/// The cancel arrives while the first site is parked: the second site is never entered.
zfn cancel_at_first_site() u32 {
    const x = zcall leaf_a(1) + zcall g(2);
    g_a_tail += 1;
    return x;
}

/// The cancel arrives while the second site is parked, with `f` already delivered. The defer laid
/// down between the two sites belongs to the second site's cleanup live set; the one after it does
/// not exist yet at that point.
zfn cancel_at_second_site() u32 {
    defer g_b_outer_defer += 1;
    const a = zcall leaf_f(3);
    defer g_b_cleanup_saw = a;
    const b = zcall leaf_g(4);
    defer g_b_after_defer += 1;
    g_b_tail += 1;
    return a + b;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();

    {
        const task = try @spawn(alloc, cancel_at_first_site, .{});
        // Spawn drove to the first site's yield, so the cancel lands there.
        if (task.state != .yielded) return error.WantParkedAtFirstSite;
        @cancel(task, {});
        while (task.state == .yielded) @resume(task, {});
        if (task.state != .canceled) return error.WantCanceledAtFirst;
        if (g_a_tail != 0) return error.FirstTailRan;
        // The leaf still returns -- cancel is cooperative -- so its own defer runs.
        if (g_a_leaf_defer != 1) return error.LeafDeferSkipped;
        task.free(alloc);
    }

    {
        const task = try @spawn(alloc, cancel_at_second_site, .{});
        // One resume lets `leaf_f` return and drives the body into the second site, where it parks.
        if (task.state != .yielded) return error.WantParkedAtFirstSite;
        @resume(task, {});
        if (task.state != .yielded) return error.WantParkedAtSecondSite;
        if (g_b_leaf_f_defer != 1) return error.FirstLeafDeferMissing;
        if (g_b_leaf_g_defer != 0) return error.SecondLeafDeferEarly;
        @cancel(task, {});
        while (task.state == .yielded) @resume(task, {});
        if (task.state != .canceled) return error.WantCanceledAtSecond;
        if (g_b_tail != 0) return error.SecondTailRan;
        // `g` was parked and unwinds through its own return path, so its defer runs too.
        if (g_b_leaf_g_defer != 1) return error.SecondLeafDeferMissing;
        // The location of site one still holds what `leaf_f` delivered: the cut never touches it.
        if (g_b_cleanup_saw != 30) return error.CleanupSawWrongFirstResult;
        if (g_b_outer_defer != 1) return error.OuterDeferMissing;
        if (g_b_after_defer != 0) return error.UnregisteredDeferRan;
        task.free(alloc);
    }

    std.debug.print("ok cancel-two-sites-one-expression: a_leaf_defer={d} b_cleanup_saw={d}\n", .{
        g_a_leaf_defer, g_b_cleanup_saw,
    });
}

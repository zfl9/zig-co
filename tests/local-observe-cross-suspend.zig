// A local whose address is only *observed* across a suspension still needs a frame home.
//
// `localUseRole` separates an access (the storage the address names is read or written) from an
// observation (the address bits are compared, tested, prefetched or turned into an integer). An
// observation touches no storage, which is why it is not an access -- but the bits it reads are the
// local's identity, so the observation has to see the same storage the declaring segment produced.
// A pointer compare in a later segment reads whatever the stack slot holds then: the first
// segment's, or in the emitted body a slot no predecessor of the continuation defines at all.
//
// The three shapes below are the observations that reach a later segment: a compare, a `@prefetch`,
// and a slice length read off a slice that carries the address. The last local in the case runs the
// same three observations *before* the yield, which is the same-segment side: the address never
// crosses, so that local stays on the stack and the rule must not promote an observation by itself.
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

fn expect(actual: u32, expected: u32, what: []const u8) void {
    if (actual != expected) {
        std.debug.print("{s}: got {d}, want {d}\n", .{ what, actual, expected });
        @panic("local observation across a suspension");
    }
}

// A pointer compare after the yield. The emitted body's continuation reads the address value, so a
// stack home the entry block established is not dominated by it.
zfn compare_after_yield() u32 {
    var x: u32 = 5;
    const p: *u32 = &x;
    _ = @yield();
    return if (p == &x) 1 else 0;
}

// `@prefetch` after the yield: the same address value, handed to a hint instead of a compare.
zfn prefetch_after_yield() u32 {
    var x: u32 = 7;
    _ = @yield();
    @prefetch(&x, .{});
    return x;
}

// A slice whose length is read after the yield. The length lives in the slice value, but the slice
// also carries the address, so the observation is what names the local.
zfn slice_len_after_yield() u32 {
    var a: [4]u32 = .{ 1, 2, 3, 4 };
    const s: []u32 = a[0..];
    _ = @yield();
    return @intCast(s.len);
}

// The same-segment control: every observation precedes the suspension, so the local keeps its stack
// home (the slice materialization adds a second local of its own, also observed before the yield,
// so it stays on the stack too). Without this side a rule that framed every observation would still
// pass the three above.
zfn observations_before_yield() u32 {
    var a: [4]u32 = .{ 9, 0, 0, 0 };
    const s: []u32 = a[0..];
    const same: u32 = if (&a[1] == &s[1]) 1 else 0;
    @prefetch(&a[0], .{});
    const len: u32 = @intCast(s.len);
    _ = @yield();
    return same + len;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    defer _ = gpa.deinit();
    const alloc = gpa.allocator();

    {
        const task = try @spawn(alloc, compare_after_yield, .{});
        defer task.free(alloc);
        while (task.state == .yielded) @resume(task, .{});
        expect(switch (task.state) {
            .done => |value| value,
            else => @panic("compare_after_yield did not finish"),
        }, 1, "compare after yield");
    }
    {
        const task = try @spawn(alloc, prefetch_after_yield, .{});
        defer task.free(alloc);
        while (task.state == .yielded) @resume(task, .{});
        expect(switch (task.state) {
            .done => |value| value,
            else => @panic("prefetch_after_yield did not finish"),
        }, 7, "prefetch after yield");
    }
    {
        const task = try @spawn(alloc, slice_len_after_yield, .{});
        defer task.free(alloc);
        while (task.state == .yielded) @resume(task, .{});
        expect(switch (task.state) {
            .done => |value| value,
            else => @panic("slice_len_after_yield did not finish"),
        }, 4, "slice length after yield");
    }
    {
        const task = try @spawn(alloc, observations_before_yield, .{});
        defer task.free(alloc);
        while (task.state == .yielded) @resume(task, .{});
        expect(switch (task.state) {
            .done => |value| value,
            else => @panic("observations_before_yield did not finish"),
        }, 1 + 4, "observations before yield");
    }
}

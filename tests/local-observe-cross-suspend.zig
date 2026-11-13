// A local whose address is only *observed* across a suspension still needs a frame home.
//
// `LocalAddress.useRole` separates an access (the storage the address names is read or written) from an
// observation (the address bits are compared, tested or prefetched) and from a carrier-field read
// (a slice's length, a union's tag -- a sibling field of the aggregate that carries the address).
// None of the last two touches the storage the address names, which is why they are not accesses --
// but both read a value the declaring segment produced, so the observation has to see the same one.
// A pointer compare in a later segment reads whatever the stack slot holds then: the first
// segment's, or in the emitted body a slot no predecessor of the continuation defines at all.
//
// The shapes below cover the read roles that are neither accesses nor escapes: a compare and an
// optimized-mode compare and a `@prefetch` for `observe`, a slice length and a union tag for
// `carrier_field`. The last zfn in the case runs the same reads *before* the yield, which is the
// same-segment side: the address never crosses, so that local stays on the stack and the rule must
// not promote a read by itself.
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

// The same compare under `@setFloatMode(.optimized)`, which is a *different* AIR tag
// (`cmp_eq_optimized`): `Air.Inst.Tag.fromCmpOp` picks the spelling from the float mode whatever
// the operand type, so a pointer compare in an optimized scope never reaches the strict tag. The
// role table has to name both spellings -- and the vector shapes beside them -- or the crossing
// falls to `else => escape` and the local is still framed for a reason that reads as a
// publication.
zfn optimized_compare_after_yield() u32 {
    var x: u32 = 11;
    const p: *u32 = &x;
    _ = @yield();
    @setFloatMode(.optimized);
    return if (p == &x) 1 else 0;
}

// A slice whose length is read after the yield. The length lives in the slice value beside the
// pointer, so this is a `carrier_field` read rather than an address observation: it never reads the
// bits, but the slice is still the declaring segment's value.
zfn slice_len_after_yield() u32 {
    var a: [4]u32 = .{ 1, 2, 3, 4 };
    const s: []u32 = a[0..];
    _ = @yield();
    return @intCast(s.len);
}

// The same role on a union: the tag is a sibling field of the payload pointer, so reading it after
// the yield is a `carrier_field` crossing. The payload pointer stays inside the value and is only
// read in the same segment, so the tag is what puts the local in the frame.
zfn union_tag_after_yield() u32 {
    const Payload = union(enum) { scalar: u32, pointer: *u32 };
    var x: u32 = 41;
    const u: Payload = .{ .pointer = &x };
    const before: u32 = switch (u) {
        .pointer => |p| p.*,
        .scalar => |v| v,
    };
    _ = @yield();
    const tag: u32 = switch (u) {
        .pointer => 1,
        .scalar => 0,
    };
    return before + tag;
}

// The same-segment control: every read precedes the suspension, so the local keeps its stack home
// (the slice materialization adds a second local of its own, also read before the yield, so it
// stays on the stack too). Without this side a rule that framed every such read would still pass
// the shapes above.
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
        const task = try @spawn(alloc, optimized_compare_after_yield, .{});
        defer task.free(alloc);
        while (task.state == .yielded) @resume(task, .{});
        expect(switch (task.state) {
            .done => |value| value,
            else => @panic("optimized_compare_after_yield did not finish"),
        }, 1, "optimized compare after yield");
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
        const task = try @spawn(alloc, union_tag_after_yield, .{});
        defer task.free(alloc);
        while (task.state == .yielded) @resume(task, .{});
        expect(switch (task.state) {
            .done => |value| value,
            else => @panic("union_tag_after_yield did not finish"),
        }, 41 + 1, "union tag after yield");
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

// Measurement fixture for the frame cost of a zero-sized local. Three zfns, one shape each: a
// plain runtime parameter, the same plus a zero-sized local read through `&e` across a suspend,
// and the same with a declared `align(64)`. The `frame-bytes:` debug line of each body is the
// reading; `docs/perf-baseline.md` §2.17 quotes it.
const std = @import("std");

const Empty = struct {};
const Aligned = struct { u: u0 align(64) };

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

zfn base(x: u32) u32 {
    _ = @yield();
    return x;
}

zfn zeroLocal(x: u32) u32 {
    var e: Empty = .{};
    const p = @intFromPtr(&e);
    _ = @yield();
    return x + @as(u32, @intFromBool(@intFromPtr(&e) == p));
}

zfn alignedLocal(x: u32) u32 {
    var e: Aligned = .{ .u = 0 };
    const p = @intFromPtr(&e);
    _ = @yield();
    return x + @as(u32, @intFromBool(@intFromPtr(&e) == p));
}

pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    defer {
        if (gpa_state.deinit() == .leak) @panic("leak");
    }
    const a = gpa_state.allocator();
    inline for (.{ .{ base, 2 }, .{ zeroLocal, 1 }, .{ alignedLocal, 1 } }) |case| {
        const t = try @spawn(a, case[0], .{case[1]});
        defer t.free(a);
        while (t.state == .yielded) @resume(t, .{});
        switch (t.state) {
            .done => |v| if (v != 2) return error.BadResult,
            else => return error.NotDone,
        }
    }
}

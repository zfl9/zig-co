// A struct result's field pointer is derived before `@yield` and used after the suspension on a
// second thread. The ret_ptr-derived field pointer crosses the suspension, so the result location
// must live in the callee frame slot; the terminal ret_load copies it to the caller's result slot
// before the source store runs. Expect 14.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

const Pair = struct { a: u32, b: u32 };

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = u32;
};

zfn make(v: u32) Pair {
    return .{ .a = blk: {
        const r = @yield();
        break :blk r + v;
    }, .b = 2 };
}

zfn worker() u32 {
    var out: Pair = .{ .a = 0, .b = 0 };
    out = zcall make(5);
    return out.a + out.b;
}

const Shared = struct {
    task: ?*@Task() = null,
    got: u32 = 0,
    ok: bool = false,
};

fn drive(shared: *Shared) void {
    const t = shared.task.?;
    while (t.state == .yielded) @resume(t, 7);
    switch (t.state) {
        .done => |v| {
            shared.got = v;
            shared.ok = true;
        },
        else => {},
    }
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const t = try @spawn(heap.allocator(), worker, .{});
    defer t.free(heap.allocator());
    if (t.state != .yielded) return error.NotYielded;
    var shared: Shared = .{ .task = t };
    const th = try std.Thread.spawn(.{}, drive, .{&shared});
    th.join();
    if (!shared.ok) return error.NotDone;
    if (shared.got != 14) return error.ValueMismatch;
}

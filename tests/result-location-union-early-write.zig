// A tagged union composite return whose payload uses a result-location write before `@yield`;
// the `set_union_tag` and field pointer must hit the callee's frame result slot rather than the
// caller's hidden result location. The task's later drive runs on a second thread. Expect 12.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

const Tagged = union(enum) { a: u32, b: u32 };

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = u32;
};

zfn make(v: u32) Tagged {
    return .{ .a = blk: {
        const r = @yield();
        break :blk r + v;
    } };
}

zfn worker() u32 {
    var out: Tagged = .{ .a = 0 };
    out = zcall make(5);
    return switch (out) {
        .a => |x| x,
        .b => |x| x,
    };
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
    if (shared.got != 12) return error.ValueMismatch;
}

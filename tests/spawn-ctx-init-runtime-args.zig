// The fourth argument carries running values, not just constants: an expression at the spawn
// site is evaluated before the task exists and handed to the hook, which builds the head from
// them. Fields the hook does not name are not left at their defaults for it -- a hook owns the
// whole value -- so the struct-literal form inside `init` is what reuses the declared ones.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    total: u32,
    label_len: usize,
    tag: u8 = 0xA5,
    pub const Result = void;
    pub const ResumeArg = struct {};

    pub fn init(self: *@This(), addend: u32, scale: usize) void {
        // Runtime arguments land in the named fields, while `tag` takes its declared default
        // through the struct-literal form: once a context type declares `init`, the head is
        // whatever the hook makes of it, and the struct-literal form is how a hook reuses the
        // field defaults it did not name.
        self.* = .{ .total = (addend * 3) % 1000, .label_len = scale };
    }
};

var seen_total: u32 = 0;
var seen_len: usize = 0;
var seen_tag: u8 = 0;

zfn worker() void {
    const ctx = &@task().ctx;
    seen_total = ctx.total;
    seen_len = ctx.label_len;
    seen_tag = ctx.tag;
    _ = @yield();
}

fn make_addend() u32 {
    return 7;
}

pub fn main() !void {
    var gpa_state: Heap = .{};
    defer gpa_state.deinit();
    const gpa = gpa_state.allocator();
    const root = try @spawn(gpa, worker, .{}, .{ make_addend(), @sizeOf(u64) });
    defer root.free(gpa);
    if (seen_total != 21) return error.RuntimeArgumentNotForwarded;
    if (seen_len != @sizeOf(u64)) return error.RuntimeLengthNotForwarded;
    if (seen_tag != 0xA5) return error.UntouchedFieldNotConstructed;
    if (root.ctx.total != 21) return error.HeadDisagreesWithZfn;
    while (root.state == .yielded) @resume(root, .{});
}

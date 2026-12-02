// One record naming the value twice is still one reader: `UsersIndex.add` keeps one edge per
// `(def, user)` pair (placement counts readers, not operand mentions), and one redirect rewrites
// both operand slots. The framed gear makes the count visible -- `readers=1 loads=1` -- while a direct
// value spends one payload load for the same reason and prints no line at all.
const std = @import("std");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = u32;
};

fn add(a: u32, b: u32) u32 {
    return a + b;
}

zfn worker() u32 {
    const v: u32 = @yield();
    _ = @yield();
    return add(v, v);
}

pub fn main() !void {
    const t = try @spawn(std.heap.page_allocator, worker, .{});
    defer t.free(std.heap.page_allocator);
    if (t.state != .yielded) return error.NotYielded;
    @resume(t, 21);
    if (t.state != .yielded) return error.NotYielded;
    @resume(t, 0);
    if (t.state.done != 42) return error.ValueMismatch;
}

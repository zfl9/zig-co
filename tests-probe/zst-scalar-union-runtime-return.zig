// A single-variant union returned from a runtime local. Expect: .done with the only tag.
// The earlier union probe returned a literal; this one keeps the value in a runtime variable across
// a suspension, so Sema cannot replace the return operand with a void constant.
const std = @import("std");

const One = union(enum) { only: void };

pub const ZTaskContext = struct {
    pub const Result = One;
    pub const ResumeArg = struct {};
};

zfn worker(flag: bool) One {
    var u: One = .only;
    if (flag) u = .only;
    _ = @yield();
    return u;
}

pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa_state.allocator();
    const t = try @spawn(a, worker, .{true});
    while (t.state == .yielded) @resume(t, .{});
    switch (t.state) {
        .done => |v| switch (v) {
            .only => if (@sizeOf(@TypeOf(v)) != 0) return error.BadResult,
        },
        else => return error.NotDone,
    }
}

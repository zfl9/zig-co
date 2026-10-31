// A single-variant union returned from a runtime local. Expect: .done with the only tag.
// The literal-return test (`zst-return-one-union`) covers the fold; this one keeps the value in a
// runtime variable across a suspension, so the return operand is a real value, not a constant.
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

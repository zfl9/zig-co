// A runtime [1]u0 result through @spawn. Expect: .done, zero-sized.
// The literal-return control passed; keeping the array in a runtime local prevents Sema from folding
// the whole return operand away and tests the actual value lowering.
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = [1]u0;
    pub const ResumeArg = struct {};
};

zfn worker(flag: bool) [1]u0 {
    var a: [1]u0 = .{0};
    if (flag) a[0] = 0;
    _ = @yield();
    return a;
}

pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa_state.allocator();
    const t = try @spawn(a, worker, .{true});
    while (t.state == .yielded) @resume(t, .{});
    switch (t.state) {
        .done => |v| {
            if (@sizeOf(@TypeOf(v)) != 0) return error.BadResult;
        },
        else => return error.NotDone,
    }
}

// Empty error set with a ZST success payload: Result = error{}!Empty. The error union has only the
// success value, but its error code still occupies bytes; check that the result path handles the
// zero-sized payload without inventing an error. The bare set is the boundary of the same rule and
// is refused where it is declared: it names no error, so it has no value to store in `state.done`
// (`tests-reject/rej-ztask-result-empty-error-set.zig`).
const std = @import("std");
const Heap = @import("lib/Heap.zig");

const E = error{};
const Empty = struct {};

pub const ZTaskContext = struct {
    pub const Result = E!Empty;
    pub const ResumeArg = struct {};
};

zfn worker() E!Empty {
    _ = @yield();
    return .{};
}

pub fn main() !void {
    var gpa_state: Heap = .{};
    defer gpa_state.deinit();
    const a = gpa_state.allocator();
    const t = try @spawn(a, worker, .{});
    defer t.free(a);
    while (t.state == .yielded) @resume(t, .{});
    switch (t.state) {
        .done => |v| {
            const got = v catch return error.UnexpectedError;
            if (@sizeOf(@TypeOf(got)) != 0) return error.BadResult;
        },
        else => return error.NotDone,
    }
}

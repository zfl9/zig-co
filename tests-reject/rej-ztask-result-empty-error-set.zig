// error: ZTaskContext.Result must be able to hold a value, found 'error{}'
// note: Result declared here
// The completed state carries the Result payload in the task head, so the declaration has to name a
// type a body can produce. An empty error set names no error: the body could only write `undefined`
// there, and a read of it is judged unreachable, so the head would carry a payload no driver can
// consume. The zfn here returns `void`, so the declaration is the only suspect; the same predicate
// (`Type.isNoReturn`) refuses `noreturn` (`rej-ztask-result-noreturn.zig`), and an error union over
// the empty set stays accepted (`tests/zst-return-empty-error-union.zig`).
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = error{};
};

zfn worker() void {
    _ = @yield();
}

pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const t = try @spawn(gpa_state.allocator(), worker, .{});
    _ = t;
}

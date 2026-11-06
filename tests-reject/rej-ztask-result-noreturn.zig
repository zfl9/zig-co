// error: ZTaskContext.Result must be able to hold a value, found 'noreturn'
// note: Result declared here
// The completed state carries the Result payload in the task head, so the declaration has to name a
// type a body can produce. A `noreturn` result would give the head a `state.done` no body can reach,
// and the task could never be released. The zfn here returns `void`, so the declaration is the only
// suspect: without this gate the refusal would surface at `@spawn` as a result mismatch naming the
// spawn target instead of the type that is wrong.
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = noreturn;
};

zfn worker() void {
    _ = @yield();
}

pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const t = try @spawn(gpa_state.allocator(), worker, .{});
    _ = t;
}

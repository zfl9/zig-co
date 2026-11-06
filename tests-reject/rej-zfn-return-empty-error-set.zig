// error: zfn return type must be able to hold a value, found 'error{}'
// note: the head's 'state.done' payload must hold a value a caller reads back, and this type has none
// An empty error set names no error, so `error{}` has no value either: the body can only reach its
// completion path through `undefined`, and a read of it is judged unreachable upstream. The refusal
// is the same predicate that refuses `noreturn` (`Type.isNoReturn`, "a read of this type never
// produces a value"), not a list of type names; an error *union* over the empty set stays accepted,
// because its success payload is a value (`tests/zst-return-empty-error-union.zig`).
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = error{};
    pub const ResumeArg = struct {};
};

zfn worker() error{} {
    _ = @yield();
    return undefined;
}

pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const t = try @spawn(gpa_state.allocator(), worker, .{});
    _ = t;
}

// error: ZTaskContext.Result must not be comptime-only, found 'type'
// note: Result declared here
// The completed state carries the Result payload in the task head, so the declaration has to name a
// type with a representation. No zfn could produce the value either -- a comptime-only result is
// refused where a zfn registers it -- so the declaration is refused here rather than leaving every
// @spawn to fail on a result mismatch that names the wrong suspect. The note is the half that makes
// the message actionable: the refusal fires at the zfn or the spawn site, neither of which is where
// the offending type was written.
const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = type;
    pub const ResumeArg = u32;
};
zfn f() void {
    _ = @yield();
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const t = try @spawn(gpa.allocator(), f, .{});
    _ = t;
}

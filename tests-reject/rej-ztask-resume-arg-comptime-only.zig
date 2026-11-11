// error: ZTaskContext.ResumeArg must not be comptime-only, found 'type'
// note: ResumeArg declared here
// A resume argument crosses a frame boundary: the driver writes it into the `.resuming` payload and
// the suspended body reads it back, so it needs storage. A comptime-only declaration names no value to
// store, and the body would have no way to receive it. Zero-bit runtime types stay accepted. The
// note names the declaration, because the refusal itself fires at the zfn that reads the argument.
const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = void;
    pub const ResumeArg = type;
};
zfn leaf() void {
    const T = @yield();
    _ = T;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const t = try @spawn(gpa.allocator(), leaf, .{});
    _ = t;
}

// error: 'ResumeArg' is not marked 'pub'
// note: declared here
// Same split as `Result`: Sema types `@yield`/`@resume` from this declaration, and the template
// builds the `.resuming` payload from it. A private declaration is accepted by one reader and
// silently treated as absent by the other, which turns the payload into a zero-sized field; the
// contract requires a public declaration instead.
const std = @import("std");

pub const ZContext = struct {
    pub const Result = u32;
    const ResumeArg = u32;
};

zfn worker() u32 {
    const v = @yield();
    return v;
}

pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    _ = try @spawn(gpa_state.allocator(), worker, .{});
}

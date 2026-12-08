// error: 'ResumeArg' is not marked 'pub'
// note: declared here
// Same visibility rule as `Result`: Sema types `@yield`/`@resume` from this declaration and derives
// from it the `.resuming` payload type it hands to `std.co.Task`. A private declaration would be
// visible to a z site in the root file and invisible to one in an imported file, so validity
// would depend on where the z construct sits; the contract requires a public declaration instead.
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

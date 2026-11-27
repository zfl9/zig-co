// error: 'ZContext' is not marked 'pub'
// note: declared here
// The context declaration is read from more than one file: Sema at each z site, and the
// `std.ztask.Task` template inside the standard library. A private root declaration is visible to
// the reader that happens to sit in the root file and invisible to the template, so the two would
// derive different task heads. The contract therefore requires a public declaration, not merely one
// the analyzing file can reach.
const std = @import("std");

const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn worker() u32 {
    @yield();
    return 1;
}

pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    _ = try @spawn(gpa_state.allocator(), worker, .{});
}

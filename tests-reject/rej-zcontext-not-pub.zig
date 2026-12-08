// error: 'ZContext' is not marked 'pub'
// note: declared here
// The context declaration lives in the root file, while the z sites that read it may sit in any
// file of the compilation. A private root declaration is visible to a z site in the root file and
// invisible to one in an imported file, so whether a program compiled would depend on where the z
// construct sits. The contract therefore requires a public declaration, not merely one the
// analyzing file can reach.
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

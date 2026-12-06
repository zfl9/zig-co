// Booked bug: with -fstrip plus safety-off in a batch root, a zfn that catches allocPrint's
// error returns a wrong string. The case exits with ContentMismatch instead of "21-42!".
//
// Reproduce at source stamp 36f10d75 (this file is the batch root; the fixture is the case):
//   ./zig build-exe tests-bug/bug-zfn-catch-result-ptr-strip-wrong-value.zig \
//     -OReleaseFast -fstrip --cache-dir work/cache/local \
//     --global-cache-dir work/cache/global \
//     -femit-bin=work/tmp/scratch/bug-catch-strip
//   work/tmp/scratch/bug-catch-strip fmt-allocprint-cross
// Replace the flags with -OReleaseSmall for the same result. The same source passes in Debug,
// ReleaseFast without -fstrip and ReleaseSafe -fstrip. A green Debug `run-bug.sh` does not clear
// this booking.
//
// Repair route: the hidden result pointer in the stripped AIR of the batch-root variant has a
// type inconsistent with the zfn's declared user result, so the success-path store writes the
// wrong bytes. Fix the UserRet registration/lookup, then promote the case to tests/ and remove
// this exhibit and its fixture.
const batch = @import("lib/batch.zig");

pub const ZContext = struct {
    pub const Result = anyerror![]u8;
    pub const ResumeArg = void;
};

fn run_case_0() anyerror!void {
    return @import("lib/fmt-allocprint-cross.zig").main();
}

pub const z_cases = [_]batch.Case{
    .{ .name = "fmt-allocprint-cross", .run = run_case_0 },
};

pub fn main() !void {
    try batch.dispatch(&z_cases);
}

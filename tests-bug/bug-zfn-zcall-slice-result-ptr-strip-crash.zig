// Booked bug: with -fstrip plus safety-off in a batch root, a zfn returning an error union of
// u16 after two slice-returning zcall sites crashes (SIGSEGV / core dump) instead of returning
// 54. The stripped AIR bits the hidden result pointer into `*[]const u8`, the child zfn's user
// result, instead of `*error{BadA,BadB}!u16`; the success-path store then writes a pointer where
// the driver expects the four-byte error union.
//
// Reproduce at source stamp 36f10d75 (this file is the batch root; the fixture is the case):
//   ./zig build-exe tests-bug/bug-zfn-zcall-slice-result-ptr-strip-crash.zig \
//     -OReleaseFast -fstrip --cache-dir work/cache/local \
//     --global-cache-dir work/cache/global \
//     -femit-bin=work/tmp/scratch/bug-slice-strip
//   work/tmp/scratch/bug-slice-strip string-slice-cross
// Replace the flags with -OReleaseSmall for the same crash. Control readings at the same stamp:
// standalone compilation, Debug, ReleaseFast without -fstrip and ReleaseSafe -fstrip all pass.
// A green Debug `run-bug.sh` does not clear this booking.
//
// Repair route: fix the zfn UserRet registration/lookup so the stripped AIR names the declared
// result type, then promote the case to tests/ and remove this exhibit and its fixture.
const batch = @import("lib/batch.zig");

pub const ZContext = struct {
    pub const Result = error{ BadA, BadB }!u16;
    pub const ResumeArg = void;
};

fn run_case_0() anyerror!void {
    return @import("lib/string-slice-cross.zig").main();
}

pub const z_cases = [_]batch.Case{
    .{ .name = "string-slice-cross", .run = run_case_0 },
};

pub fn main() !void {
    try batch.dispatch(&z_cases);
}

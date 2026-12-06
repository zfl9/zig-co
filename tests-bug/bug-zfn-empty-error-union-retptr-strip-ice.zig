// Booked bug: a batch root with -fstrip plus safety-off makes the compiler ICE on a zfn whose
// user result is an empty error union (`error{}!u8`). The failure is `body-walk-ret-result`
// from src/z_lowering/Emitter.zig: the emitter needs a result pointer but the prologue built
// none for this body.
//
// Reproduce at source stamp 36f10d75 (this file is the batch root; the fixture is the case):
//   ./zig build-exe tests-bug/bug-zfn-empty-error-union-retptr-strip-ice.zig \
//     -OReleaseFast -fstrip --cache-dir work/cache/local \
//     --global-cache-dir work/cache/global -fno-emit-bin
//   ./zig build-exe tests-bug/bug-zfn-empty-error-union-retptr-strip-ice.zig \
//     -OReleaseSmall --cache-dir work/cache/local \
//     --global-cache-dir work/cache/global -fno-emit-bin
// The same source passes in Debug, ReleaseFast without -fstrip and ReleaseSafe -fstrip, both
// standalone and in a batch root. A green Debug `run-bug.sh` does not clear this booking.
//
// Repair route: the UserRet side table gives this zfn a result type inconsistent with its
// declared return in the stripped AIR; fix that registration/lookup, then promote the case to
// tests/ under its coverage name and remove this exhibit and its fixture.
const batch = @import("lib/batch.zig");

pub const ZContext = struct {
    pub const Result = error{}!u8;
    pub const ResumeArg = void;
};

fn run_case_0() anyerror!void {
    return @import("lib/control-if-else-chain.zig").main();
}

pub const z_cases = [_]batch.Case{
    .{ .name = "control-if-else-chain", .run = run_case_0 },
};

pub fn main() !void {
    try batch.dispatch(&z_cases);
}

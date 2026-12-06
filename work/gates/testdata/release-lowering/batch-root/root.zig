// Batch-root fixture for work/gates/check-release-lowering.sh.
//
// A batch root is one compilation unit: this root declares the shared `ZContext`, imports a case
// that declares its own `ZContext`, and reaches the case through the dispatcher's function pointer.
// Under `-fstrip` plus safety-off the imported case's zfns are the only shape that exposed a UserRet
// side table keyed by two different number spaces: a declaration nav index aliased another zfn's
// function index, so the worker's hidden result pointer was typed as the leaf's slice. The wrong
// type survives compilation; only running the binary shows it, which is why the gate compiles and
// runs this root.
//
// The case and its helpers are frozen copies: the root's imports must stay inside the root file's
// module path, and this fixture has to outlive the one-off exhibit it came from.
const batch = @import("batch.zig");

pub const ZContext = struct {
    pub const Result = error{ BadA, BadB }!u16;
    pub const ResumeArg = void;
};

fn run_case_0() anyerror!void {
    return @import("string-slice-cross.zig").main();
}

pub const z_cases = [_]batch.Case{
    .{ .name = "string-slice-cross", .run = run_case_0 },
};

pub fn main() !void {
    try batch.dispatch(&z_cases);
}

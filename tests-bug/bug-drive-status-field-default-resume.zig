// Booked bug: an ordinary function containing @resume is lowered before any zfn declaration
// publishes std.co.DriveStatus. A struct field default value references the function, and
// instantiating that struct with `Req{}` resolves the default and reaches the function body;
// z_lowering rejects the @resume with `could not read the @resume or @cancel drive
// (drive-status-missing)`.
//
// This is a normal `build-exe` reproduction; the test-build/reflection trigger reported for
// chinadns-ng is not required.
//
// Reproduce with the stage3 binary at source stamp
// 358b7a938284de84927e8604a538bfbac45dd1969824255550b2ff0a0c442175:
//   ZIG_CO_ALLOW_STALE=1 ./work/run-bug.sh bug-drive-status-field-default-resume
// Current verdict: CRASH 1/1 (compiler exits rc=1, error at on_req_done, note
// `drive-status-missing`); run-bug.sh classifies the internal-compiler-error line as CRASH.
//
// Repair route: publish std.co.DriveStatus from the Sema task contract/task-type path
// (getZContract/getZTypes) before ordinary task sites reach lowering; then promote this case
// to tests/ and delete the exhibit from tests-bug/.
const Req = struct {
    callback: *const fn (*@Task()) void = on_req_done,
};

fn on_req_done(task: *@Task()) void {
    @resume(task, {});
}

pub fn main() void {
    _ = Req{};
}

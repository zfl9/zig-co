//! Imported by co-task-type-decls.zig: the library side of the `@Task()` type declarations.
//!
//! A library's leaf zfn receives its resume value from a callback parameter and returns its
//! callback result, so the library can name both types without depending on how the root spells
//! its `ZContext` declarations. `@Task().Result` and `@Task().ResumeArg` are the exported
//! anchors: reading them from this file is the check the importing case pins.

/// The callback argument type this library's driver hands to `@resume`.
pub const ResumeArg = u64;

/// The result type this library's callbacks produce.
pub const Result = u32;

/// Fail the compilation when the root context's derived types disagree with this library's
/// callback signature. The check lives in the library, which is the code that would otherwise
/// have to assume the root spelled its declarations the same way.
pub fn requireTaskTypes() void {
    comptime {
        if (@Task().ResumeArg != ResumeArg) @compileError("ZContext.ResumeArg disagrees with the library callback argument");
        if (@Task().Result != Result) @compileError("ZContext.Result disagrees with the library callback result");
    }
}

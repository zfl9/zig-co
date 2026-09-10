// error: invalid builtin function: '@frame'
// The removed async builtin @frame must be rejected in the front end (its BuiltinFn definition is gone);
// it must not reach Sema and trip the stub.
pub fn main() void {
    _ = @frame();
}

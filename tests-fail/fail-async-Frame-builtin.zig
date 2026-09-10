// error: invalid builtin function: '@Frame'
// The removed async builtin @Frame must be rejected in the front end (its BuiltinFn definition is gone);
// it must not reach Sema and trip the stub.
pub fn main() void {
    var f: @Frame(main) = undefined;
    _ = f;
}

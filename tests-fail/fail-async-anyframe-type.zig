// error: use of undeclared identifier
// The removed async type anyframe must be rejected as a plain identifier in the front end (lexer/parser);
// it must not produce @anyframe_type ZIR or hit a Sema unreachable (that used to panic).
pub fn main() void {
    var f: anyframe = undefined;
    _ = f;
}

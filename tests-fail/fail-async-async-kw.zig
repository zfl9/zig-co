// error: expected ';' after statement
// The removed async keyword must be rejected as a plain identifier in the front end;
// it must not reach AstGen/Sema (and must never panic).
pub fn main() void {
    async {}
}

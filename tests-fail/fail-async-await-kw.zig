// error: expected ';' after statement
// The removed await keyword must be rejected as a plain identifier in the front end;
// it must not reach AstGen/Sema (and must never panic).
pub fn main() void {
    _ = await foo();
}
fn foo() void {}

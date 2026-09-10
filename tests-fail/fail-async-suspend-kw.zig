// error: expected ';' after statement
// The removed suspend keyword must be rejected as a plain identifier in the front end (lexer/parser);
// it must not produce @suspend ZIR or trip a Sema stub (and must never panic).
pub fn main() void {
    suspend {}
}

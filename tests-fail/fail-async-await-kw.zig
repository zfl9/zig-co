// error: expected ';' after statement
// 旧 async 残留关键字 await（早已删除）应在前端被拦截为普通标识符，
// 不允许进入 AstGen/Sema（更不允许 panic）。
pub fn main() void {
    _ = await foo();
}
fn foo() void {}

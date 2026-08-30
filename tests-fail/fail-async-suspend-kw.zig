// error: expected ';' after statement
// 旧 async 残留关键字 suspend 应在最前端（词法/语法层）被拦截为普通标识符，
// 不允许产生 @suspend ZIR 或触发 Sema stub（更不允许 panic）。
pub fn main() void {
    suspend {}
}

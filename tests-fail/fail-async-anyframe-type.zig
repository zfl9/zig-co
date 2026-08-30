// error: use of undeclared identifier
// 旧 async 残留类型 anyframe 应在最前端（词法/语法层）被拦截为普通标识符，
// 不允许产生 @anyframe_type ZIR 或触发 Sema 的 unreachable（曾 panic）。
pub fn main() void {
    var f: anyframe = undefined;
    _ = f;
}

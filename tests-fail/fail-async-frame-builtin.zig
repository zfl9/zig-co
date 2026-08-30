// error: invalid builtin function: '@frame'
// 旧 async 残留内置 @frame 应在前端被拦截（BuiltinFn 已删定义），
// 不允许进入 Sema 触发 stub。
pub fn main() void {
    _ = @frame();
}

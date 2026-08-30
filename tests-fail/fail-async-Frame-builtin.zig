// error: invalid builtin function: '@Frame'
// 旧 async 残留内置 @Frame 应在前端被拦截（BuiltinFn 已删定义），
// 不允许进入 Sema 触发 stub。
pub fn main() void {
    var f: @Frame(main) = undefined;
    _ = f;
}

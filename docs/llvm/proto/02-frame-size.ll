; ============================================================
; 02-frame-size.ll — 帧大小/对齐的编译期回读机制原型
; Zig 需要 @Frame(counter) 是值类型 → @sizeOf/@alignOf 必须 comptime 可知。
; 方法: 生成一个"尺寸函数"，CoroSplit 之后 coro.size/coro.align
;       会折叠成常量，编译器回读这个常量。
; 本文件验证: split 后这两个 intrinsic 是否真的变成常量。
; ============================================================

declare token @llvm.coro.id(i32, ptr, ptr, ptr)
declare ptr @llvm.coro.begin(token, ptr)
declare void @llvm.coro.end(ptr, i1, token)
declare i64 @llvm.coro.size.i64()
declare i64 @llvm.coro.align.i64()

@counter.align = global i64 0

define i64 @counter.frame.size() presplitcoroutine {
entry:
  %dummy = alloca [256 x i8], align 32
  %storage = getelementptr inbounds [256 x i8], ptr %dummy, i32 0, i32 0
  %id = call token @llvm.coro.id(i32 16, ptr null, ptr null, ptr null)
  %hdl = call ptr @llvm.coro.begin(token %id, ptr %storage)
  %size = call i64 @llvm.coro.size.i64()
  %align = call i64 @llvm.coro.align.i64()
  store i64 %align, ptr @counter.align
  call void @llvm.coro.end(ptr %hdl, i1 false, token none)
  ret i64 %size
}

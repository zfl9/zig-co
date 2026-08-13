; ============================================================
; 03-multi-suspend.ll — 多个挂起点 + 跨挂起存活的局部变量 + coro.save 分离
; 验证点:
;   1. 多个挂起点 → frame 里的 suspend index + resume 里的 switch
;   2. 局部变量 %i 跨挂起存活 → LLVM 自动 spill 进 frame
;   3. coro.save 与 coro.suspend 分离："先注册回调，再挂起"
;      (io_uring/epoll 场景: 回调可能在 suspend 之前就触发 resume)
; ============================================================

declare token @llvm.coro.id(i32, ptr, ptr, ptr)
declare ptr @llvm.coro.begin(token, ptr)
declare i8 @llvm.coro.suspend(token, i1)
declare token @llvm.coro.save(ptr)
declare ptr @llvm.coro.free(token, ptr)
declare void @llvm.coro.end(ptr, i1, token)
declare void @llvm.coro.resume(ptr)
declare void @llvm.coro.destroy(ptr)
declare i32 @printf(ptr, ...)

@.fmt.a  = private unnamed_addr constant [15 x i8] c"[coro] A i=%d\0A\00"
@.fmt.b  = private unnamed_addr constant [15 x i8] c"[coro] B i=%d\0A\00"
@.fmt.cb = private unnamed_addr constant [28 x i8] c"[coro] callback registered\0A\00"

define ptr @pingpong.ramp(ptr %frame.storage, i32 %n) presplitcoroutine {
entry:
  %id = call token @llvm.coro.id(i32 16, ptr null, ptr null, ptr null)
  %hdl = call ptr @llvm.coro.begin(token %id, ptr %frame.storage)
  br label %phase.a

phase.a:
  %i = phi i32 [ %n, %entry ], [ %i2, %phase.b ]
  %p1 = call i32 (ptr, ...) @printf(ptr @.fmt.a, i32 %i)
  %i1 = add i32 %i, 1
  ; ===== coro.save 分离：先让帧进入"可恢复"状态 =====
  %save1 = call token @llvm.coro.save(ptr %hdl)
  ; ===== 模拟：把帧注册给异步回调（回调完成时会 resume 这个帧）=====
  %p2 = call i32 (ptr, ...) @printf(ptr @.fmt.cb)
  %sus1 = call i8 @llvm.coro.suspend(token %save1, i1 false)
  switch i8 %sus1, label %suspend.block [
    i8 0, label %phase.b
    i8 1, label %cleanup
  ]

phase.b:
  %p3 = call i32 (ptr, ...) @printf(ptr @.fmt.b, i32 %i1)
  %i2 = add i32 %i1, 1
  %sus2 = call i8 @llvm.coro.suspend(token none, i1 false)
  switch i8 %sus2, label %suspend.block [
    i8 0, label %phase.a
    i8 1, label %cleanup
  ]

cleanup:
  %free.mem = call ptr @llvm.coro.free(token %id, ptr %hdl)
  ; 前端从未分配 → 不生成 free（与 01 相同）
  br label %suspend.block

suspend.block:
  call void @llvm.coro.end(ptr %hdl, i1 false, token none)
  ret ptr %hdl
}

define i32 @main() {
entry:
  %buf = alloca [256 x i8], align 32
  %storage = getelementptr inbounds [256 x i8], ptr %buf, i32 0, i32 0
  %hdl = call ptr @pingpong.ramp(ptr %storage, i32 100)
  call void @llvm.coro.resume(ptr %hdl)
  call void @llvm.coro.resume(ptr %hdl)
  call void @llvm.coro.resume(ptr %hdl)
  call void @llvm.coro.resume(ptr %hdl)
  call void @llvm.coro.destroy(ptr %hdl)
  ret i32 0
}

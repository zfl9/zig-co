; ============================================================
; 01-basic.ll — suspend fn 原型：零堆分配（调用者提供帧存储）
; 对应 Zig 语义:
;   suspend fn counter(start: i32, limit: i32) void {
;       var i = start;
;       while (i < limit) { log(i); suspend; i += 1; }
;   }
; 验证点:
;   1. frame 完全使用调用者传入的 buffer，无 malloc/free
;   2. coro.begin 返回的句柄 vs 传入 buffer 的关系（是否偏移）
;   3. coro.free 在"前端从未分配"时返回什么
;   4. destroy 路径 = 挂起中销毁，能执行"模拟 defers"的清理代码
; 注意: 本文件用 LLVM 22 语法 (coro.end 返回 void; opaque pointer)
;       zig 0.15.2 内置 LLVM 20.1.2, 那里 coro.end 返回 i1 (集成时改回)
; ============================================================

declare token @llvm.coro.id(i32, ptr, ptr, ptr)
declare ptr @llvm.coro.begin(token, ptr)
declare i8 @llvm.coro.suspend(token, i1)
declare ptr @llvm.coro.free(token, ptr)
declare void @llvm.coro.end(ptr, i1, token)
declare void @llvm.coro.resume(ptr)
declare void @llvm.coro.destroy(ptr)
declare i32 @printf(ptr, ...)

@.fmt.suspend = private unnamed_addr constant [21 x i8] c"[coro] suspend i=%d\0A\00"
@.fmt.destroy = private unnamed_addr constant [21 x i8] c"[coro] destroy i=%d\0A\00"
@.fmt.free    = private unnamed_addr constant [24 x i8] c"[coro] coro.free -> %p\0A\00"
@.fmt.hdl     = private unnamed_addr constant [29 x i8] c"[main] storage=%p handle=%p\0A\00"

; ramp：调用者传入帧存储指针 —— 前端永不生成 malloc
define ptr @counter.ramp(ptr %frame.storage, i32 %start, i32 %limit) presplitcoroutine {
entry:
  %id = call token @llvm.coro.id(i32 16, ptr null, ptr null, ptr null)
  %hdl = call ptr @llvm.coro.begin(token %id, ptr %frame.storage)
  br label %loop

loop:
  %i = phi i32 [ %start, %entry ], [ %inc, %resume.part ]
  %p1 = call i32 (ptr, ...) @printf(ptr @.fmt.suspend, i32 %i)
  %inc = add i32 %i, 1
  %sus = call i8 @llvm.coro.suspend(token none, i1 false)
  switch i8 %sus, label %suspend.block [
    i8 0, label %resume.part
    i8 1, label %destroy.part
  ]

resume.part:
  %cond = icmp slt i32 %inc, %limit
  br i1 %cond, label %loop, label %cleanup

destroy.part:
  ; ===== 模拟 Zig defers：挂起中被销毁时执行的清理逻辑 =====
  %p2 = call i32 (ptr, ...) @printf(ptr @.fmt.destroy, i32 %i)
  br label %cleanup

cleanup:
  ; 前端协议：如果分配过内存就释放。我们从未分配，因此这里只
  ; 查询 coro.free 的返回值（学习它的行为），不生成任何 free 调用。
  %free.mem = call ptr @llvm.coro.free(token %id, ptr %hdl)
  %p3 = call i32 (ptr, ...) @printf(ptr @.fmt.free, ptr %free.mem)
  br label %suspend.block

suspend.block:
  call void @llvm.coro.end(ptr %hdl, i1 false, token none)
  ret ptr %hdl
}

define i32 @main() {
entry:
  %buf = alloca [256 x i8], align 32
  %storage = getelementptr inbounds [256 x i8], ptr %buf, i32 0, i32 0
  %hdl = call ptr @counter.ramp(ptr %storage, i32 10, i32 13)
  %p = call i32 (ptr, ...) @printf(ptr @.fmt.hdl, ptr %storage, ptr %hdl)
  call void @llvm.coro.resume(ptr %hdl)   ; 打印 11
  call void @llvm.coro.resume(ptr %hdl)   ; 打印 12
  call void @llvm.coro.resume(ptr %hdl)   ; 13 >= 13 → 运行完
  call void @llvm.coro.destroy(ptr %hdl)  ; 完成后 destroy（释放协议：无 free）
  ret i32 0
}
